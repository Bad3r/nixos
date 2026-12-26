# Copyright (c) 2026 Bad3r
"""Undo the worktree changes of an update that was stopped before it wrote the index.

Runs at the top of the worktree, where the paths that git prints are relative to.
"""

import contextlib
import os
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from collections.abc import Iterable, Iterator

GITLINK = b"160000"
ABSENT = b"000000"


def _parents(path: bytes) -> Iterator[bytes]:
    while b"/" in path:
        path = path.rsplit(b"/", 1)[0]
        yield path


def _git(*args: str, stdin: bytes = b"", index: str | None = None, check: bool = True) -> bytes:
    env = os.environ | ({"GIT_INDEX_FILE": index} if index else {})
    return subprocess.run(
        ["git", *args], input=stdin, stdout=subprocess.PIPE, env=env, check=check
    ).stdout


def _git_paths(*args: str, index: str | None = None) -> set[bytes]:
    return set(_git(*args, "-z", index=index).split(b"\0")) - {b""}


def _file(path: bytes) -> Path:
    return Path(os.fsdecode(path))


def _behind_link(path: bytes) -> bool:
    return any(_file(parent).is_symlink() for parent in _parents(path))


def _remove(path: bytes) -> None:
    _file(path).unlink()
    for parent in _parents(path):
        try:
            _file(parent).rmdir()
        except OSError:
            break


def _remove_empty(path: bytes) -> None:
    """Remove the directory without files that the update left in place of a file."""
    if _file(path).is_symlink() or _behind_link(path):
        return
    tree = list(os.walk(path, topdown=False))
    if any(files for _, _, files in tree):
        return
    for directory, _, _ in tree:
        with contextlib.suppress(OSError):
            _file(directory).rmdir()


def _changes(revision: str) -> dict[bytes, tuple[bytes, bytes]]:
    """Map each path that the update changes to its new mode and object."""
    output = _git("diff-tree", "-r", "-z", "--no-renames", "HEAD", revision, "--")
    fields = output.split(b"\0")
    changes = {}
    for entry, path in zip(fields[::2], fields[1::2], strict=False):
        _, mode, _, oid, _ = entry.split(b" ")
        changes[path] = (mode, oid)
    return changes


def _written(changes: dict[bytes, tuple[bytes, bytes]]) -> set[bytes]:
    """Return the paths whose file is the one that the update writes."""
    files = {p: entry for p, entry in changes.items() if entry[0] not in (ABSENT, GITLINK)}
    with tempfile.TemporaryDirectory() as directory:
        index = f"{directory}/index"
        entries = (mode + b" " + oid + b"\t" + path for path, (mode, oid) in files.items())
        _git("update-index", "-z", "--index-info", stdin=_joined(entries), index=index)
        _git("update-index", "-q", "--refresh", index=index, check=False)
        return set(files) - _git_paths("diff-files", "--name-only", index=index)


def _cut_off(revision: str, path: bytes) -> bool:
    """Tell whether the file is only the beginning of the one that the update writes."""
    file = _file(path)
    if file.is_symlink() or not file.is_file() or _behind_link(path):
        return False
    content = file.read_bytes()
    if not content:
        return True
    target = os.fsencode(revision) + b":" + path
    return _git("cat-file", "--filters", os.fsdecode(target), check=False).startswith(content)


def _joined(items: Iterable[bytes]) -> bytes:
    return b"".join(item + b"\0" for item in items)


def main() -> int:
    """Restore what the index has; leave the user's own changes in place."""
    revision = sys.argv[1]
    changes = _changes(revision)
    cached = _git_paths("ls-files", "--cached")
    written = _written(changes)
    # A full disk or a kill cuts off the file that git was writing. Comparing it
    # needs the .gitattributes of the update, so nothing is removed before.
    intact = (cached - _git_paths("diff-files", "--name-only")) | written
    cut_off = {
        path
        for path, (mode, _) in changes.items()
        if mode not in (ABSENT, GITLINK) and path not in intact and _cut_off(revision, path)
    }
    # After a kill, the next run needs the .gitattributes to compare the rest.
    for path in sorted(written | cut_off, key=lambda p: p.endswith(b".gitattributes")):
        _remove(path)
    for path in cached & changes.keys():
        _remove_empty(path)

    # The update deletes files before it writes others.
    missing = (p for p in changes if p in cached and not os.path.lexists(p))
    restore = _joined(p for p in missing if not _behind_link(p))
    # A path that cannot be restored counts as a local change.
    _git("checkout-index", "-z", "--stdin", stdin=restore, check=False)

    # What is left of the added files was edited since. Staged, it goes into the
    # stash. Git cannot stash a file that takes the place of a tracked
    # directory, or the reverse.
    taken = cached | {parent for p in cached for parent in _parents(p)}
    stage = (
        p
        for p, (mode, _) in changes.items()
        if mode not in (ABSENT, GITLINK)
        and p not in taken
        and cached.isdisjoint(_parents(p))
        and (_file(p).is_file() or _file(p).is_symlink())
        and not _behind_link(p)
    )
    _git("update-index", "--add", "-z", "--stdin", stdin=_joined(stage))
    return 0


if __name__ == "__main__":
    sys.exit(main())
