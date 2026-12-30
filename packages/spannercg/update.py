#!/usr/bin/env nix-shell
#! nix-shell -i python3 --packages python3
# Copyright (c) 2026 Bad3r

"""Update script for spannercg, tracking the Bad3r/spannercg fork main branch."""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path
from typing import Any, cast

PACKAGE_NAME = "spannercg"
OWNER = "Bad3r"
REPO = "spannercg"
UPSTREAM_OWNER = "cloudspannerecosystem"
BRANCH = "main"
SHA_PATTERN = re.compile(r"[0-9a-f]{40}")
DATE_PATTERN = re.compile(r"(\d{4}-\d{2}-\d{2})T")
SEMVER_PATTERN = re.compile(r"\d+(?:\.\d+)+(?:[-+][0-9A-Za-z.-]+)?")


SCRIPTS_DIR = Path(__file__).resolve().parent.parent.parent / "scripts"
sys.path.insert(0, str(SCRIPTS_DIR))

from updater_bootstrap import bootstrap  # noqa: E402

FLAKE_ROOT, PACKAGE_DIR = bootstrap(__file__, PACKAGE_NAME)
HASHES_FILE = PACKAGE_DIR / "hashes.json"
PACKAGE_ATTR = f"{FLAKE_ROOT}#spannercg"
sys.path.insert(0, str(FLAKE_ROOT / "scripts"))

from updater import (  # noqa: E402
    calculate_dependency_hash,
    calculate_url_hash,
    fetch_github_latest_tag_version,
    fetch_json,
    load_hashes,
    restored_on_error,
    save_hashes,
)
from updater.version import compare_versions  # noqa: E402


def latest_commit() -> tuple[str, str]:
    """Resolve the configured branch head to its commit SHA and committer date."""
    data = fetch_json(f"https://api.github.com/repos/{OWNER}/{REPO}/commits/{BRANCH}")
    if not isinstance(data, dict):
        msg = f"Expected a commit object, got {type(data)}"
        raise TypeError(msg)
    rev = data.get("sha")
    commit = data.get("commit")
    committer = commit.get("committer") if isinstance(commit, dict) else None
    stamp = committer.get("date") if isinstance(committer, dict) else None
    if not isinstance(rev, str) or SHA_PATTERN.fullmatch(rev) is None:
        msg = f"Invalid commit sha for {OWNER}/{REPO}: {rev!r}"
        raise ValueError(msg)
    match = DATE_PATTERN.match(stamp) if isinstance(stamp, str) else None
    if match is None:
        msg = f"Invalid commit date for {OWNER}/{REPO}: {stamp!r}"
        raise ValueError(msg)
    return rev, match.group(1)


def fetch_package_version(rev: str) -> str:
    """Fetch and validate the base semver version from package.json at ``rev``."""
    data = fetch_json(
        f"https://raw.githubusercontent.com/{OWNER}/{REPO}/{rev}/package.json",
    )
    if not isinstance(data, dict):
        msg = f"Expected package.json object, got {type(data)}"
        raise TypeError(msg)
    base_version = data.get("version")
    if not isinstance(base_version, str) or SEMVER_PATTERN.fullmatch(base_version) is None:
        msg = f"Invalid package.json version for {OWNER}/{REPO}@{rev}: {base_version!r}"
        raise ValueError(msg)
    return base_version


def report_newer_upstream(base_version: str) -> None:
    """Print a notice when upstream has tagged a release the fork has not merged."""
    upstream = fetch_github_latest_tag_version(UPSTREAM_OWNER, REPO)
    if compare_versions(base_version, upstream) < 0:
        print(
            f"Notice: {UPSTREAM_OWNER}/{REPO} has {upstream}, but {OWNER}/{REPO} "
            f"{BRANCH} is based on {base_version}; merge upstream into the fork",
        )


def parse_args() -> argparse.Namespace:
    """Parse command-line arguments."""
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--check-release",
        action="store_true",
        help="validate commit and package metadata without fetching archive hashes",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="recalculate hashes even when the commit is unchanged",
    )
    return parser.parse_args()


def main() -> None:
    """Update spannercg to the latest commit on the fork branch."""
    args = parse_args()
    data = load_hashes(HASHES_FILE)
    current = cast("str", data.get("rev", ""))
    rev, date = latest_commit()
    base_version = fetch_package_version(rev)
    version = f"{base_version}-unstable-{date}"

    print(f"Current: {current or '<none>'}")
    print(f"Latest:  {rev} ({version})")
    report_newer_upstream(base_version)

    if args.check_release:
        print("Release metadata is valid")
        return

    if current == rev and not args.force:
        print("Already up to date")
        return

    print("Calculating source hash...")
    src_hash = calculate_url_hash(
        f"https://github.com/{OWNER}/{REPO}/archive/{rev}.tar.gz",
        unpack=True,
    )

    new_data: dict[str, Any] = {
        "version": version,
        "rev": rev,
        "srcHash": src_hash,
        "cargoHash": data.get("cargoHash", ""),
        "npmDepsHash": data.get("npmDepsHash", ""),
    }

    with restored_on_error(HASHES_FILE):
        new_data["cargoHash"] = calculate_dependency_hash(
            f"{PACKAGE_ATTR}.kernel",
            "cargoHash",
            HASHES_FILE,
            new_data,
        )
        new_data["npmDepsHash"] = calculate_dependency_hash(
            PACKAGE_ATTR,
            "npmDepsHash",
            HASHES_FILE,
            new_data,
        )
        save_hashes(HASHES_FILE, new_data)

    print(f"Updated {HASHES_FILE.relative_to(FLAKE_ROOT)} to {version} ({rev[:12]})")


if __name__ == "__main__":
    main()
