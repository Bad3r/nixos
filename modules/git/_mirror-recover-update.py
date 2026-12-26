# Copyright (c) 2026 Bad3r
"""Finish an update that only failed to move the branch, or undo what a stopped one wrote.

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


def _git(
    *args: str,
    stdin: bytes = b"",
    index: str | None = None,
    attributes: str | None = None,
    check: bool = True,
) -> bytes:
    """Run git, with the .gitattributes files of a commit in place of the worktree's if given."""
    env = os.environ | ({"GIT_INDEX_FILE": index} if index else {})
    if attributes:
        env["GIT_ATTR_SOURCE"] = attributes
    return subprocess.run(
        ["git", *args], input=stdin, stdout=subprocess.PIPE, env=env, check=check
    ).stdout


def _git_paths(
    command: str, *args: str, index: str | None = None, attributes: str | None = None
) -> set[bytes]:
    return set(_git(command, "-z", *args, index=index, attributes=attributes).split(b"\0")) - {b""}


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
    output = _git(
        "diff-tree",
        "-r",
        "-z",
        "--no-renames",
        "--ignore-submodules=none",
        "HEAD",
        revision,
        "--",
    )
    fields = output.split(b"\0")
    changes = {}
    for entry, path in zip(fields[::2], fields[1::2], strict=False):
        _, mode, _, oid, _ = entry.split(b" ")
        changes[path] = (mode, oid)
    return changes


def _index_is_updated(changes: dict[bytes, tuple[bytes, bytes]]) -> bool:
    """Tell whether the reset wrote the index, which it does after every file.

    Something can be staged since, so the index may differ from the update's commit.
    """
    differing = _git_paths(
        "diff-index",
        "--cached",
        "--name-only",
        "--no-renames",
        "--ignore-submodules=none",
        "HEAD",
        "--",
    )
    return changes.keys() <= differing


def _written(revision: str, changes: dict[bytes, tuple[bytes, bytes]]) -> set[bytes]:
    """Return the paths whose file is the one that the update writes.

    Git converts files as the update's .gitattributes say, also before it writes those.
    """
    files = {p: entry for p, entry in changes.items() if entry[0] not in (ABSENT, GITLINK)}
    with tempfile.TemporaryDirectory() as directory:
        index = f"{directory}/index"
        entries = (mode + b" " + oid + b"\t" + path for path, (mode, oid) in files.items())
        _git("update-index", "-z", "--index-info", stdin=_joined(entries), index=index)
        _git("update-index", "-q", "--refresh", index=index, attributes=revision, check=False)
        return set(files) - _git_paths(
            "diff-files", "--name-only", index=index, attributes=revision
        )


def _cut_off(revision: str, path: bytes) -> bool:
    """Tell whether the file is only the beginning of the one that the update writes."""
    file = _file(path)
    if file.is_symlink() or not file.is_file() or _behind_link(path):
        return False
    content = file.read_bytes()
    if not content:
        return True
    target = os.fsencode(revision) + b":" + path
    whole = _git("cat-file", "--filters", os.fsdecode(target), attributes=revision, check=False)
    return whole.startswith(content)


def _joined(items: Iterable[bytes]) -> bytes:
    return b"".join(item + b"\0" for item in items)


def main() -> int:
    """Restore what the index has; leave the user's own changes in place."""
    revision, started_from = sys.argv[1:]
    changes = _changes(revision)
    head = _git("rev-parse", "HEAD").decode().strip()
    # A commit made since the update stopped needs its backup before the branch moves.
    if head == started_from and _index_is_updated(changes):
        _git("update-ref", "HEAD", revision, started_from)
        return 0
    cached = _git_paths("ls-files", "--cached")
    written = _written(revision, changes)
    # A full disk or a kill cuts off the file that git was writing.
    intact = (cached - _git_paths("diff-files", "--name-only")) | written
    cut_off = {
        path
        for path, (mode, _) in changes.items()
        if mode not in (ABSENT, GITLINK) and path not in intact and _cut_off(revision, path)
    }
    for path in written | cut_off:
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
    try:
        sys.exit(main())
    except subprocess.CalledProcessError:
        sys.exit(1)  # Git printed its own error.
