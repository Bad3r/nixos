# Copyright (c) 2026 Bad3r

"""Hashes file I/O utilities for Nix package updaters."""

from __future__ import annotations

import json
import signal
from contextlib import contextmanager
from typing import TYPE_CHECKING, Any, NoReturn, cast

if TYPE_CHECKING:
    from collections.abc import Iterator
    from pathlib import Path
    from types import FrameType


def _exit_on_signal(signum: int, _frame: FrameType | None) -> NoReturn:
    # A second signal must not cut the restore short.
    for other in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(other, signal.SIG_IGN)
    raise SystemExit(128 + signum)


@contextmanager
def restored_on_error(path: Path) -> Iterator[None]:
    """Put the file's contents back when the block raises or is interrupted.

    A new version left there would make the next run report "Already up to date".

    Args:
        path: Path to hashes.json file

    """
    original_text = path.read_text()
    # By default SIGTERM and SIGHUP end Python without running a finally block.
    # An ignored signal stays ignored, as under nohup.
    signals = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
    handlers = {signum: signal.getsignal(signum) for signum in signals}
    for signum in signals:
        if handlers[signum] is not signal.SIG_IGN:
            signal.signal(signum, _exit_on_signal)

    try:
        yield
    except BaseException:
        mask = signal.pthread_sigmask(signal.SIG_BLOCK, signals)
        try:
            path.write_text(original_text)
        finally:
            signal.pthread_sigmask(signal.SIG_SETMASK, mask)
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
    path.write_text(json.dumps(data, indent="\t") + "\n")
