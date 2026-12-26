# Copyright (c) 2026 Bad3r
"""Delete the entries of a trash directory ten days after they were trashed.

The first argument is the trash directory, the second one the directory that the
service may change. A sandboxed program can write to some of these directories, so
everything is opened relative to an open directory and no link is followed.
"""

import contextlib
import os
import re
import secrets
import shutil
import stat
import sys
from datetime import datetime, timedelta
from pathlib import Path

MAX_AGE = timedelta(days=10)
SUFFIX = ".trashinfo"
# What only this script names a directory in the files directory, to delete it.
EXPIRING = re.compile(r"\.rip-expiring-[0-9a-f]{16}-")


def _report(message: str) -> None:
    print(message, file=sys.stderr)


def _mount_points() -> list[str]:
    """Return the mount points, which mountinfo lists with octal escapes."""
    lines = Path("/proc/self/mountinfo").read_bytes().splitlines()
    return [
        os.fsdecode(re.sub(rb"\\([0-7]{3})", lambda m: bytes([int(m[1], 8)]), line.split(b" ")[4]))
        for line in lines
    ]


def _blocked(trash: int, writable: str | None) -> str | None:
    """Tell why nothing in the open trash directory may be deleted."""
    path = str(Path(f"/proc/self/fd/{trash}").readlink())
    mounts = _mount_points()
    # trash-put moves a directory together with the mounts inside it.
    for mount in mounts:
        if mount.startswith(f"{path}/"):
            return f"{mount} is still mounted"
    # systemd mounts the one writable directory at its resolved path. With a
    # link in its place, the service could change another directory.
    if writable is not None and (
        writable not in mounts or not f"{path}/".startswith(f"{writable}/")
    ):
        return f"{writable} is behind a link"
    return None


def _deletion_date(info: int, record: str) -> datetime:
    """Read when the entry was trashed.

    Raises:
        ValueError: The record is not a file or has no valid date.
    """
    # Opening a FIFO would wait for a writer.
    fd = os.open(record, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=info)
    with os.fdopen(fd, encoding="utf-8", errors="replace") as file:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            msg = "not a file"
            raise ValueError(msg)
        for line in file:
            if line.startswith("DeletionDate="):
                # trash-put writes the local time without an offset.
                return datetime.strptime(line.strip(), "DeletionDate=%Y-%m-%dT%H:%M:%S")  # noqa: DTZ007
    msg = "no deletion date"
    raise ValueError(msg)


def _names(directory: int | None) -> list[str]:
    return [] if directory is None else sorted(os.listdir(directory))  # noqa: PTH208


def _remove(files: int, name: str) -> None:
    """Delete a file, or rename a directory so that `rip -u` cannot restore it.

    Deleting would go on in a directory that is restored meanwhile.
    """
    # Restored or emptied during the run.
    with contextlib.suppress(FileNotFoundError):
        if stat.S_ISDIR(os.stat(name, dir_fd=files, follow_symlinks=False).st_mode):
            # Unique, because an earlier one of the same name can be left.
            expiring = os.fsencode(f".rip-expiring-{secrets.token_hex(8)}-{name}")[:255]
            os.rename(name, expiring, src_dir_fd=files, dst_dir_fd=files)
        else:
            os.unlink(name, dir_fd=files)


def _clear(path: str, files: int, info: int | None) -> int:
    """Delete what `_remove` renamed, and report what else has no record."""
    status = 0
    # trash-put writes the record first, so what is listed here has one below.
    names = _names(files)
    records = set(_names(info))
    for name in names:
        if f"{name}{SUFFIX}" in records:
            continue
        if not EXPIRING.match(name):
            _report(f"kept, it has no record of when it was trashed: {path}/files/{name}")
            continue
        try:
            # Taken by this run, or left by an earlier one.
            with contextlib.suppress(FileNotFoundError):
                shutil.rmtree(name, dir_fd=files)
        except OSError as error:
            _report(f"left in the trash: {path}/files/{name}: {error}")
            status = 1
    return status


def _expire(path: str, files: int, info: int | None) -> int:
    status = 0
    limit = datetime.now() - MAX_AGE  # noqa: DTZ005
    for record in _names(info):
        name = record.removesuffix(SUFFIX)
        # Without a name, these would stand for the files directory or the trash.
        if name == record or name in {"", ".", ".."}:
            _report(f"kept, not the record of an entry: {path}/info/{record}")
            continue
        try:
            if _deletion_date(info, record) >= limit:
                continue
        except FileNotFoundError:
            # Restored or emptied during the run, as below.
            continue
        except (OSError, ValueError) as error:
            _report(f"kept, its record is unreadable: {path}/files/{name}: {error}")
            continue
        try:
            _remove(files, name)
            with contextlib.suppress(FileNotFoundError):
                os.unlink(record, dir_fd=info)
        except OSError as error:
            _report(f"left in the trash: {path}/files/{name}: {error}")
            status = 1
    return status | _clear(path, files, info)


def _open(path: str, parent: int | None = None) -> int | None:
    """Open a directory that is no link, or return None when it is missing."""
    try:
        return os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
    except FileNotFoundError:
        return None


def _run(path: str, writable: str | None) -> int:
    # The home trash is normally a link to the store.
    if Path(path).is_symlink():
        _report(f"not emptying: {path} is a link")
        return 0
    try:
        if (trash := _open(path)) is None:
            return 0
        if reason := _blocked(trash, writable):
            _report(f"not emptying: {reason}")
            return 1
        files = _open("files", trash)
        info = _open("info", trash)
    except OSError as error:
        _report(f"not emptying {path}: {error}")
        return 1
    if files is None:
        return 0
    return _expire(path, files, info)


def main() -> int:
    """Delete the expired entries, and report what stays for another reason."""
    # Without this, a link with a slash after it would be followed.
    path = os.path.normpath(sys.argv[1])
    if path.startswith("/"):
        return _run(path, os.path.normpath(sys.argv[2]) if len(sys.argv) > 2 else None)  # noqa: PLR2004
    _report(f"not emptying {path}: not an absolute path")
    return 1


if __name__ == "__main__":
    sys.exit(main())
