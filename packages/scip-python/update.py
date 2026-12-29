#!/usr/bin/env nix-shell
#! nix-shell -i python3 --packages python3
# Copyright (c) 2026 Bad3r

"""Update script for scip-python."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path
from typing import cast

PACKAGE_NAME = "scip-python"
NPM_LATEST_URL = "https://registry.npmjs.org/@sourcegraph/scip-python/latest"

SCRIPTS_DIR = Path(__file__).resolve().parent.parent.parent / "scripts"
sys.path.insert(0, str(SCRIPTS_DIR))

from updater_bootstrap import bootstrap  # noqa: E402

FLAKE_ROOT, PACKAGE_DIR = bootstrap(__file__, PACKAGE_NAME)
HASHES_FILE = PACKAGE_DIR / "hashes.json"
sys.path.insert(0, str(FLAKE_ROOT / "scripts"))

from updater import (  # noqa: E402
    calculate_url_hash,
    fetch_json,
    load_hashes,
    save_hashes,
)


def parse_args() -> argparse.Namespace:
    """Parse command-line arguments."""
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--check-release",
        action="store_true",
        help="validate release metadata without fetching archive hashes",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="recalculate hashes even when the version is unchanged",
    )
    return parser.parse_args()


def fetch_latest_release() -> tuple[str, str]:
    """Fetch latest @sourcegraph/scip-python version and tarball URL from npm."""
    meta = fetch_json(NPM_LATEST_URL)
    if not isinstance(meta, dict):
        msg = f"Unexpected npm metadata payload: expected object, got {type(meta).__name__}"
        raise TypeError(msg)

    version = meta.get("version")
    if not isinstance(version, str) or not version:
        msg = "Unexpected npm metadata payload: missing non-empty 'version' string"
        raise ValueError(msg)

    dist = meta.get("dist")
    if not isinstance(dist, dict):
        msg = "Unexpected npm metadata payload: missing 'dist' object"
        raise TypeError(msg)

    tarball = dist.get("tarball")
    if not isinstance(tarball, str) or not tarball:
        msg = "Unexpected npm metadata payload: missing non-empty 'dist.tarball' string"
        raise ValueError(msg)

    return version, tarball


def main() -> None:
    """Update scip-python to the latest npm release."""
    args = parse_args()
    data = load_hashes(HASHES_FILE)
    current = cast("str", data["version"])
    latest, tarball = fetch_latest_release()

    print(f"Current: {current}")
    print(f"Latest:  {latest}")

    if args.check_release:
        print("Release metadata is valid")
        return

    if current == latest and not args.force:
        print("Already up to date")
        return

    print("Calculating source hash...")
    src_hash = calculate_url_hash(tarball, unpack=False)
    save_hashes(HASHES_FILE, {"version": latest, "srcHash": src_hash})
    print(f"Updated {HASHES_FILE.relative_to(FLAKE_ROOT)} to {latest}")


if __name__ == "__main__":
    main()
