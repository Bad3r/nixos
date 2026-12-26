# Copyright (c) 2026 Bad3r

"""Hashes file I/O utilities for Nix package updaters."""

from __future__ import annotations

import json
import os
import signal
from contextlib import contextmanager
from typing import TYPE_CHECKING, Any, NoReturn, cast

if TYPE_CHECKING:
    from collections.abc import Iterator
    from pathlib import Path
    from types import FrameType


_SIGNALS = (signal.SIGINT, signal.SIGQUIT, signal.SIGTERM, signal.SIGHUP)


def _replace_text(path: Path, text: str) -> None:
    # A signal waits until the file is complete, and never finds it empty.
    temporary = path.with_name(f".{path.name}.tmp")
    mask = signal.pthread_sigmask(signal.SIG_BLOCK, _SIGNALS)
    try:
        temporary.write_text(text)
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)
        signal.pthread_sigmask(signal.SIG_SETMASK, mask)


@contextmanager
def restored_on_error(path: Path) -> Iterator[None]:
    """Put the file's contents back when the block raises or is interrupted.

    A new version left there would make the next run report "Already up to date".

    Args:
        path: Path to the file with the version and its hashes

    """
    original_text = path.read_text()
    # By default SIGQUIT, SIGTERM and SIGHUP end Python without running a finally block.
    # An ignored signal stays ignored, as under nohup.
    handlers = {signum: signal.getsignal(signum) for signum in _SIGNALS}

    def restore_and_exit(signum: int, _frame: FrameType | None) -> NoReturn:
        # Restore here: the exception can cut the except clause below short.
        _replace_text(path, original_text)
        raise SystemExit(128 + signum)

    for signum in _SIGNALS:
        if handlers[signum] is not signal.SIG_IGN:
            signal.signal(signum, restore_and_exit)

    try:
        yield
    except BaseException:
        _replace_text(path, original_text)
        raise
    finally:
        for signum, handler in handlers.items():
            signal.signal(signum, handler)


def load_hashes(path: Path) -> dict[str, Any]:
    """Load hashes.json file.

    Args:
        path: Path to hashes.json file

    Returns:
        Parsed JSON data as dictionary

    """
    return cast("dict[str, Any]", json.loads(path.read_text()))


def save_hashes(path: Path, data: dict[str, Any]) -> None:
    """Save hashes.json with consistent formatting.

    Args:
        path: Path to hashes.json file
        data: Dictionary to save

    """
    _replace_text(path, json.dumps(data, indent="\t") + "\n")
