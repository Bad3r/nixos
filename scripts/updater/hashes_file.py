# Copyright (c) 2026 Bad3r

"""Hashes file I/O utilities for Nix package updaters."""

from __future__ import annotations

import fcntl
import json
import os
import shutil
import signal
from contextlib import contextmanager
from typing import TYPE_CHECKING, Any, NoReturn, cast

if TYPE_CHECKING:
    from collections.abc import Generator
    from pathlib import Path
    from types import FrameType


# The directories that this process holds.
_locked: set[Path] = set()

_SIGNALS = (signal.SIGINT, signal.SIGQUIT, signal.SIGTERM, signal.SIGHUP)


class UpdateRunningError(RuntimeError):
    """Another updater is changing the same package."""


class UnfinishedUpdateError(RuntimeError):
    """An earlier updater left the file without restoring it."""


def _backup_path(path: Path) -> Path:
    return path.with_name(f".{path.name}.orig")


@contextmanager
def package_lock(path: Path) -> Generator[None]:
    """Keep other updaters away from the file, or fail when one is at work on it.

    A failed updater puts the old contents back, which would undo the other one's.
    The lock is on the directory, because every write replaces the file.
    """
    directory = path.parent.resolve()
    if directory in _locked:
        yield
        return
    descriptor = os.open(directory, os.O_RDONLY | os.O_DIRECTORY)
    try:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            msg = f"Another updater is changing {path}. Run this one again when it is done."
            raise UpdateRunningError(msg) from None
        # A killed updater leaves its backup, and so does one that could not put it back.
        # The file may have been edited since, so it is not put back here.
        backup = _backup_path(path)
        if backup.exists() and backup.read_bytes() == path.read_bytes():
            backup.unlink()
        if backup.exists():
            msg = (
                f"An earlier update of {path} was killed or could not restore the file. "
                f"The old contents are in {backup}. Move that file back over {path.name}, "
                "then run this again. Delete it only if you fixed the current contents "
                "yourself, which can have an unbuilt version or a placeholder hash."
            )
            raise UnfinishedUpdateError(msg)
        _locked.add(directory)
        try:
            yield
        finally:
            _locked.discard(directory)
    finally:
        os.close(descriptor)


def replace_text(path: Path, text: str) -> None:
    """Write a file in one step, unless another updater is changing it.

    A signal waits until the file is complete, and never finds it empty.

    Args:
        path: Path to the file
        text: Its new contents

    """
    temporary = path.with_name(f".{path.name}.tmp")
    with package_lock(path):
        mask = signal.pthread_sigmask(signal.SIG_BLOCK, _SIGNALS)
        try:
            temporary.write_text(text)
            os.replace(temporary, path)  # noqa: PTH105 -- the tests patch this name
        finally:
            try:
                temporary.unlink(missing_ok=True)
            finally:
                signal.pthread_sigmask(signal.SIG_SETMASK, mask)


def _copy(path: Path, backup: Path) -> None:
    """Copy a file so that the backup is complete whenever it exists."""
    temporary = backup.with_name(f"{backup.name}.tmp")
    try:
        shutil.copy(path, temporary)
        with temporary.open("rb") as copy:
            os.fsync(copy.fileno())
        temporary.rename(backup)
    except BaseException:
        temporary.unlink(missing_ok=True)
        raise


@contextmanager
def restored_on_error(path: Path) -> Generator[None]:
    """Put the file's contents back when the block raises or is interrupted.

    A new version left there would make the next run report "Already up to date".
    No other updater can change the file meanwhile.

    Args:
        path: Path to the file with the version and its hashes

    """
    with package_lock(path), _restored_on_error(path):
        yield


@contextmanager
def _restored_on_error(path: Path) -> Generator[None]:  # noqa: C901
    # By default SIGQUIT, SIGTERM and SIGHUP end Python without running a finally block.
    # An ignored signal stays ignored, as under nohup.
    handlers = {signum: signal.getsignal(signum) for signum in _SIGNALS}
    backup = _backup_path(path)
    old = path.read_text()
    # Inside another block for the same file, the backup is that block's.
    nested = backup.exists()

    def restore() -> None:
        try:
            if not nested:
                os.replace(backup, path)  # noqa: PTH105
        except FileNotFoundError:
            # A second signal moved it already, or `git clean` deleted it.
            pass
        except OSError as error:
            error.add_note(f"The old contents are in {backup}")
            raise
        if path.read_text() != old:
            replace_text(path, old)

    def restore_and_exit(signum: int, _frame: FrameType | None) -> NoReturn:
        # Restore here: the exception can cut the except clause below short.
        restore()
        raise SystemExit(128 + signum)

    # A signal waits until the handlers can remove the backup.
    mask = signal.pthread_sigmask(signal.SIG_BLOCK, _SIGNALS)
    try:
        # Copied first: a failed build can leave no room to write the contents again.
        if not nested:
            _copy(path, backup)
    except BaseException:
        signal.pthread_sigmask(signal.SIG_SETMASK, mask)
        raise
    for signum in _SIGNALS:
        if handlers[signum] is not signal.SIG_IGN:
            signal.signal(signum, restore_and_exit)

    try:
        signal.pthread_sigmask(signal.SIG_SETMASK, mask)
        yield
    except BaseException:
        restore()
        raise
    else:
        if not nested:
            backup.unlink(missing_ok=True)
    finally:
        for signum, handler in handlers.items():
            signal.signal(signum, handler)


def load_hashes(path: Path) -> dict[str, Any]:
    """Load hashes.json file, unless another updater is changing it.

    That one writes the new version before its hashes are known.

    Args:
        path: Path to hashes.json file

    Returns:
        Parsed JSON data as dictionary

    """
    with package_lock(path):
        return cast("dict[str, Any]", json.loads(path.read_text()))


def save_hashes(path: Path, data: dict[str, Any]) -> None:
    """Save hashes.json with consistent formatting.

    Args:
        path: Path to hashes.json file
        data: Dictionary to save

    """
    replace_text(path, json.dumps(data, indent="\t") + "\n")
