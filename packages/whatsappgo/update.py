#!/usr/bin/env nix-shell
#! nix-shell -i python3 --packages python3
# Copyright (c) 2026 Bad3r

"""Update script for whatsappgo."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path
from typing import cast

PACKAGE_NAME = "whatsappgo"
OWNER = "shukiv"
REPO = "whatsappgo"


SCRIPTS_DIR = Path(__file__).resolve().parent.parent.parent / "scripts"
sys.path.insert(0, str(SCRIPTS_DIR))

from updater_bootstrap import bootstrap  # noqa: E402

FLAKE_ROOT, PACKAGE_DIR = bootstrap(__file__, PACKAGE_NAME)
HASHES_FILE = PACKAGE_DIR / "hashes.json"
DESKTOP_SOURCE_ATTR = f"{FLAKE_ROOT}#whatsappgo.desktopSrc"
GO_MODULES_ATTR = f"{FLAKE_ROOT}#whatsappgo.tools.goModules"

from updater import (  # noqa: E402
    calculate_dependency_hash,
    calculate_url_hash,
    fetch_github_latest_release,
    load_hashes,
    nix_build,
    restored_on_error,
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


def main() -> None:
    """Update whatsappgo to the latest stable GitHub release."""
    args = parse_args()
    data = load_hashes(HASHES_FILE)
    current = cast("str", data["version"])
    latest = fetch_github_latest_release(OWNER, REPO)

    print(f"Current: {current}")
    print(f"Latest:  {latest}")

    if args.check_release:
        print("Release metadata is valid")
        return

    if current == latest and not args.force:
        print("Already up to date")
        return

    print("Calculating source hash...")
    src_hash = calculate_url_hash(
        f"https://github.com/{OWNER}/{REPO}/archive/refs/tags/v{latest}.tar.gz",
        unpack=True,
    )

    new_data = {
        "version": latest,
        "srcHash": src_hash,
        "vendorHash": data.get("vendorHash", ""),
    }

    with restored_on_error(HASHES_FILE):
        save_hashes(HASHES_FILE, new_data)
        print("Checking the desktop patches...")
        nix_build(DESKTOP_SOURCE_ATTR, no_link=True)
        # The module fetch applies the daemon patches.
        new_data["vendorHash"] = calculate_dependency_hash(
            GO_MODULES_ATTR,
            "vendorHash",
            HASHES_FILE,
            new_data,
        )
        save_hashes(HASHES_FILE, new_data)
    print(f"Updated {HASHES_FILE.relative_to(FLAKE_ROOT)} to {latest}")


if __name__ == "__main__":
    main()
