# Copyright (c) 2026 Bad3r
"""Undo the worktree changes of an update that was stopped before it wrote the index."""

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


class _Repo:
    def __init__(self, path: str) -> None:
        self.git_command = ["git", "-C", path]
        self.root = os.fsencode(path) + b"/"

    def git(
        self, *args: str, stdin: bytes = b"", index: str | None = None, check: bool = True
    ) -> bytes:
        env = os.environ | ({"GIT_INDEX_FILE": index} if index else {})
        return subprocess.run(
            [*self.git_command, *args], input=stdin, stdout=subprocess.PIPE, env=env, check=check
        ).stdout

    def paths(self, *args: str, index: str | None = None) -> set[bytes]:
        return set(self.git(*args, "-z", index=index).split(b"\0")) - {b""}

    def behind_link(self, path: bytes) -> bool:
        return any(Path(os.fsdecode(self.root + parent)).is_symlink() for parent in _parents(path))

    def file(self, path: bytes) -> Path:
        return Path(os.fsdecode(self.root + path))

    def remove(self, path: bytes) -> None:
        self.file(path).unlink()
        for parent in _parents(path):
            try:
                self.file(parent).rmdir()
            except OSError:
                break


def _changes(repo: _Repo, revision: str) -> dict[bytes, tuple[bytes, bytes]]:
    """Map each path that the update changes to its new mode and object."""
    output = repo.git("diff-tree", "-r", "-z", "--no-renames", "HEAD", revision, "--")
    fields = output.split(b"\0")
    changes = {}
    for entry, path in zip(fields[::2], fields[1::2], strict=False):
        _, mode, _, oid, _ = entry.split(b" ")
        changes[path] = (mode, oid)
    return changes


def _written(repo: _Repo, changes: dict[bytes, tuple[bytes, bytes]]) -> set[bytes]:
    """Return the paths whose file is the one that the update writes."""
    files = {p: entry for p, entry in changes.items() if entry[0] not in (ABSENT, GITLINK)}
    with tempfile.TemporaryDirectory() as directory:
        index = f"{directory}/index"
        entries = (mode + b" " + oid + b"\t" + path for path, (mode, oid) in files.items())
        repo.git("update-index", "-z", "--index-info", stdin=_joined(entries), index=index)
        repo.git("update-index", "-q", "--refresh", index=index, check=False)
        return set(files) - repo.paths("diff-files", "--name-only", index=index)


def _joined(items: Iterable[bytes]) -> bytes:
    return b"".join(item + b"\0" for item in items)


def main() -> int:
    """Restore what the index has; leave the user's own changes in place."""
    path, revision = sys.argv[1:]
    repo = _Repo(path)
    changes = _changes(repo, revision)
    for written in _written(repo, changes):
        repo.remove(written)

    cached = repo.paths("ls-files", "--cached")
    # The update deletes files before it writes others.
    missing = (p for p in changes if p in cached and not os.path.lexists(repo.root + p))
    restore = _joined(p for p in missing if not repo.behind_link(p))
    # A path that cannot be restored counts as a local change.
    repo.git("checkout-index", "-z", "--stdin", stdin=restore, check=False)

    # What is left of the added files was cut off while git wrote it, or edited
    # since. Staged, it goes into the stash. Git cannot stash a file that takes
    # the place of a tracked directory, or the reverse.
    cached_dirs = {parent for p in cached for parent in _parents(p)}
    stage = (
        p
        for p, (mode, _) in changes.items()
        if mode not in (ABSENT, GITLINK)
        and p not in cached | cached_dirs
        and cached.isdisjoint(_parents(p))
        and (repo.file(p).is_file() or repo.file(p).is_symlink())
        and not repo.behind_link(p)
    )
    repo.git("update-index", "--add", "-z", "--stdin", stdin=_joined(stage))
    return 0


if __name__ == "__main__":
    sys.exit(main())
