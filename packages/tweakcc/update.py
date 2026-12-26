#!/usr/bin/env nix-shell
#! nix-shell -i python3 --packages python3
# Copyright (c) 2026 Bad3r

"""Update script for tweakcc.

Upstream Piebald-AI/tweakcc does tag releases (v4.x), but this package
tracks the unstable HEAD of ``main`` to follow ongoing work that has not
yet been released. The pin is therefore a commit SHA plus the commit
date encoded as ``unstable-YYYY-MM-DD``.
"""

import argparse
import sys
from pathlib import Path
from typing import Any, cast

PACKAGE_NAME = "tweakcc"
REPO = "Piebald-AI/tweakcc"
BRANCH = "main"


SCRIPTS_DIR = Path(__file__).resolve().parent.parent.parent / "scripts"
sys.path.insert(0, str(SCRIPTS_DIR))

from updater_bootstrap import bootstrap  # noqa: E402

FLAKE_ROOT, PACKAGE_DIR = bootstrap(__file__, PACKAGE_NAME)
sys.path.insert(0, str(FLAKE_ROOT / "scripts"))

from updater import (  # noqa: E402
    calculate_dependency_hash,
    calculate_url_hash,
    fetch_json,
    load_hashes,
    nix_build,
    restored_on_error,
    save_hashes,
)

HASHES_FILE = PACKAGE_DIR / "hashes.json"
PACKAGE_ATTR = f"{FLAKE_ROOT}#tweakcc"


def latest_main_commit() -> dict[str, Any]:
    """Fetch the latest commit on ``main`` from the GitHub API."""
    url = f"https://api.github.com/repos/{REPO}/commits/{BRANCH}"
    return cast("dict[str, Any]", fetch_json(url))


def parse_args() -> argparse.Namespace:
    """Parse command-line arguments."""
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--force",
        action="store_true",
        help="recalculate hashes even when the commit is unchanged",
    )
    return parser.parse_args()


def main() -> None:
    """Update tweakcc to the latest commit on ``main``."""
    args = parse_args()
    data = load_hashes(HASHES_FILE)
    commit = latest_main_commit()
    sha = cast("str", commit["sha"])
    date = cast("str", commit["commit"]["author"]["date"])[:10]

    print(f"Current: {data['srcRev'][:12]} ({data['version']})")
    print(f"Latest:  {sha[:12]} (unstable-{date})")

    if sha == data["srcRev"] and not args.force:
        print("Already up to date")
        return

    print("Calculating source hash...")
    src_hash = calculate_url_hash(
        f"https://github.com/{REPO}/archive/{sha}.tar.gz",
        unpack=True,
    )

    new_data: dict[str, Any] = {
        "version": f"unstable-{date}",
        "srcRev": sha,
        "srcHash": src_hash,
        "pnpmDepsHash": data.get("pnpmDepsHash", ""),
    }

    with restored_on_error(HASHES_FILE):
        new_data["pnpmDepsHash"] = calculate_dependency_hash(
            PACKAGE_ATTR,
            "pnpmDepsHash",
            HASHES_FILE,
            new_data,
        )
        save_hashes(HASHES_FILE, new_data)

        print("Validating package build...")
        nix_build(PACKAGE_ATTR, no_link=True, capture_output=False)

    print(f"Updated to {new_data['version']} ({sha[:12]})")


if __name__ == "__main__":
    main()
