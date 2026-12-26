#!/usr/bin/env nix-shell
#! nix-shell -i python3 --packages python3
# Copyright (c) 2026 Bad3r

"""Update script for wappalyzer-next."""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

PACKAGE_NAME = "wappalyzer-next"
OWNER = "s0md3v"
REPO = "wappalyzer-next"


SCRIPTS_DIR = Path(__file__).resolve().parent.parent.parent / "scripts"
sys.path.insert(0, str(SCRIPTS_DIR))

from updater_bootstrap import bootstrap, host_package_attr  # noqa: E402

FLAKE_ROOT, PACKAGE_DIR = bootstrap(__file__, PACKAGE_NAME)
PACKAGE_FILE = PACKAGE_DIR / "default.nix"
PACKAGE_ATTR = host_package_attr(FLAKE_ROOT, PACKAGE_NAME)
sys.path.insert(0, str(FLAKE_ROOT / "scripts"))

from updater import (  # noqa: E402
    calculate_url_hash,
    fetch_github_latest_tag_version,
    nix_build,
    package_lock,
    replace_text,
    restored_on_error,
)


def current_version(text: str) -> str:
    """Read the packaged version from default.nix."""
    match = re.search(r'^  version = "([^"]+)";$', text, flags=re.MULTILINE)
    if match is None:
        msg = f"Could not find {PACKAGE_NAME} version in {PACKAGE_FILE}"
        raise RuntimeError(msg)
    return match.group(1)


def replace_once(
    text: str,
    pattern: str,
    replacement: str,
    description: str,
    *,
    flags: int = 0,
) -> str:
    """Replace exactly one match in default.nix."""
    updated, count = re.subn(pattern, replacement, text, flags=flags)
    if count != 1:
        msg = f"Expected one {description} match in {PACKAGE_FILE}, found {count}"
        raise RuntimeError(msg)
    return updated


def updated_package_text(version: str, src_hash: str) -> str:
    """Return default.nix with updated version and source hash."""
    text = PACKAGE_FILE.read_text(encoding="utf-8")
    updated = replace_once(
        text,
        r'^  version = "[^"]+";$',
        f'  version = "{version}";',
        "version",
        flags=re.MULTILINE,
    )
    return replace_once(
        updated,
        (
            r"(?P<prefix>  src = fetchFromGitHub \{\n"
            r'    owner = "s0md3v";\n'
            r'    repo = "wappalyzer-next";\n'
            r"    tag = version;\n"
            r'    hash = ")[^"]+(?P<suffix>";\n'
            r"  \};)"
        ),
        rf"\g<prefix>{src_hash}\g<suffix>",
        "source hash",
        flags=re.MULTILINE,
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
    """Update wappalyzer-next to the latest stable GitHub tag."""
    args = parse_args()
    # Another updater writes the new version before its build is known to work.
    with package_lock(PACKAGE_FILE):
        update(args)


def update(args: argparse.Namespace) -> None:
    """Compare the versions, then write and build the latest one."""
    package_text = PACKAGE_FILE.read_text(encoding="utf-8")
    current = current_version(package_text)
    latest = fetch_github_latest_tag_version(OWNER, REPO, prefix="")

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
        f"https://github.com/{OWNER}/{REPO}/archive/refs/tags/{latest}.tar.gz",
        unpack=True,
    )
    updated = updated_package_text(latest, src_hash)

    if updated == package_text:
        print(f"{PACKAGE_FILE.relative_to(FLAKE_ROOT)} already matches {latest}")
        return

    with restored_on_error(PACKAGE_FILE):
        replace_text(PACKAGE_FILE, updated)
        print(f"Updated {PACKAGE_FILE.relative_to(FLAKE_ROOT)} to {latest}")

        print("Validating package build...")
        nix_build(PACKAGE_ATTR, no_link=True, capture_output=False)


if __name__ == "__main__":
    main()
