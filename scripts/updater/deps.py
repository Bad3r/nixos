# Copyright (c) 2026 Bad3r

"""Dependency hash calculation utilities for Nix package updaters.

This module provides utilities for calculating dependency hashes
(cargoHash, vendorHash, npmDepsHash, outputHash) using the
dummy-hash-and-build pattern.
"""

from __future__ import annotations

import signal
from typing import TYPE_CHECKING, Any, NoReturn

from .hash import DUMMY_SHA256_HASH, extract_hash_from_build_error
from .hashes_file import save_hashes
from .nix import NixCommandError, nix_build

if TYPE_CHECKING:
    from pathlib import Path
    from types import FrameType


def _exit_on_signal(signum: int, _frame: FrameType | None) -> NoReturn:
    raise SystemExit(128 + signum)


def calculate_dependency_hash(
    package_attr: str,
    hash_key: str,
    hashes_file: Path,
    data: dict[str, Any],
) -> str:
    """Calculate dependency hash by building with dummy hash and extracting from error.

    This function:
    1. Writes data with a dummy hash to hashes.json
    2. Triggers a nix build (which will fail)
    3. Restores hashes.json, also when interrupted: a new version left there
       would make the next run report "Already up to date"
    4. Extracts the correct hash from the build error

    The caller saves data with the returned hash.

    Args:
        package_attr: Nix package attribute (e.g., ".#codex", ".#claude-code")
        hash_key: Key in data dict for the hash (e.g., "cargoHash", "vendorHash")
        hashes_file: Path to hashes.json file
        data: Dictionary containing package data

    Returns:
        Calculated hash in SRI format

    Raises:
        ValueError: If hash cannot be extracted from build error

    """
    print(f"Calculating {hash_key}...")
    original_text = hashes_file.read_text()
    # By default these two end Python without running the finally block.
    handlers = {
        signum: signal.signal(signum, _exit_on_signal) for signum in (signal.SIGTERM, signal.SIGHUP)
    }

    try:
        save_hashes(hashes_file, {**data, hash_key: DUMMY_SHA256_HASH})
        nix_build(package_attr, check=True)
    except NixCommandError as e:
        dep_hash = extract_hash_from_build_error(e.args[0])
        if not dep_hash:
            msg = f"Could not extract hash from build error:\n{e.args[0]}"
            raise ValueError(msg) from e
        return dep_hash
    finally:
        hashes_file.write_text(original_text)
        for signum, handler in handlers.items():
            signal.signal(signum, handler)
    msg = "Build succeeded with dummy hash - unexpected"
    raise ValueError(msg)
