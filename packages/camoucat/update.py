#!/usr/bin/env nix-shell
#! nix-shell -i python3 --packages python3
# Copyright (c) 2026 Bad3r

"""Update script for camoucat: the browser release, its paired launcher, fpgen and the model."""

from __future__ import annotations

import argparse
import base64
import io
import json
import re
import sys
import tarfile
import urllib.request
from pathlib import Path
from typing import Any, cast

PACKAGE_NAME = "camoucat"
REPO = "daijro/camoucat"
ASSET = "camoucat-{version}-lin.x86_64.zip"
TAG = re.compile(r"v(\d+(?:\.\d+)*-beta\.\d+)")
MODEL_URL = re.compile(r"https://github\.com/scrapfly/fingerprint-generator/releases/download/.+")
FPGEN_CEILING = (2,)
CURSORY_CEILING = (3,)


SCRIPTS_DIR = Path(__file__).resolve().parent.parent.parent / "scripts"
sys.path.insert(0, str(SCRIPTS_DIR))

from updater_bootstrap import bootstrap  # noqa: E402

FLAKE_ROOT, PACKAGE_DIR = bootstrap(__file__, PACKAGE_NAME)
HASHES_FILE = PACKAGE_DIR / "hashes.json"
sys.path.insert(0, str(FLAKE_ROOT / "scripts"))

from updater import fetch_json, load_hashes, save_hashes  # noqa: E402


def sri(hex_digest: str) -> str:
    """Return a sha256 hex digest as an SRI hash."""
    if not re.fullmatch(r"[0-9a-f]{64}", hex_digest):
        msg = f"Unexpected sha256 digest: {hex_digest!r}"
        raise RuntimeError(msg)
    return "sha256-" + base64.b64encode(bytes.fromhex(hex_digest)).decode("ascii")


def latest_release() -> tuple[str, str]:
    """Return the newest stable browser release and its Linux x86_64 asset's sha256.

    Font-bundle releases share the repository, so only vX.Y.Z-beta.N tags count.
    The digest is the one GitHub publishes for the asset, which the launcher's
    own installer checks the download against (pkgman.py).
    """
    releases = fetch_json(f"https://api.github.com/repos/{REPO}/releases?per_page=30")
    if not isinstance(releases, list):
        msg = "Expected a list of releases from the GitHub API"
        raise TypeError(msg)
    for release in cast("list[dict[str, Any]]", releases):
        match = TAG.fullmatch(str(release.get("tag_name", "")))
        if match is None or release.get("draft") or release.get("prerelease"):
            continue
        version = match.group(1)
        assets = {str(a["name"]): a for a in cast("list[dict[str, Any]]", release["assets"])}
        asset = assets.get(ASSET.format(version=version))
        if asset is None:
            continue
        digest = str(asset.get("digest") or "")
        if not digest.startswith("sha256:"):
            msg = f"GitHub publishes no sha256 for {asset['name']}"
            raise RuntimeError(msg)
        return version, digest.removeprefix("sha256:")
    msg = f"No stable {REPO} release with a Linux x86_64 build"
    raise RuntimeError(msg)


def pypi(name: str, version: str | None = None) -> dict[str, Any]:
    """Return PyPI's JSON for a project, or for one of its releases."""
    path = name if version is None else f"{name}/{version}"
    return cast("dict[str, Any]", fetch_json(f"https://pypi.org/pypi/{path}/json"))


def _find_sdist(
    release_files: list[dict[str, Any]], *, exact_pin: bool = False
) -> dict[str, Any] | None:
    """Prefer an available sdist, allowing a yanked fallback for an exact dependency."""
    yanked = None
    for entry in release_files:
        if entry.get("packagetype") == "sdist":
            if not entry.get("yanked"):
                return entry
            if yanked is None:
                yanked = entry
    return yanked if exact_pin else None


def sdist(release_files: list[dict[str, Any]]) -> dict[str, Any]:
    """Return the source distribution for an exact dependency."""
    entry = _find_sdist(release_files, exact_pin=True)
    if entry is not None:
        return entry
    msg = "The release has no source distribution"
    raise RuntimeError(msg)


def _stable(version: str) -> tuple[int, ...] | None:
    return (
        tuple(int(p) for p in version.split(".")) if re.fullmatch(r"\d+(\.\d+)*", version) else None
    )


def _exact_pin(release: dict[str, Any], name: str) -> str:
    """The version a release's requirements pin name to with ==."""
    for requirement in cast("list[str]", release["info"].get("requires_dist") or []):
        match = re.fullmatch(
            rf"{re.escape(name)}\s*(\(\s*)?==\s*([^\s)]+)(?(1)\s*\))", requirement.strip()
        )
        if match is not None:
            return match.group(2)
    msg = f"{release['info']['name']} {release['info']['version']} pins no exact {name}"
    raise RuntimeError(msg)


def _member_json(url: str, name: str) -> dict[str, Any]:
    """Read one JSON file from the sdist at url, read by name, never extracted."""
    with urllib.request.urlopen(url, timeout=60) as response:  # noqa: S310 - PyPI https
        data = response.read()
    with tarfile.open(fileobj=io.BytesIO(data)) as archive:
        try:
            member = archive.extractfile(name)
        except KeyError:
            member = None
        if member is None:
            msg = f"{name} is not a file in {url}"
            raise RuntimeError(msg)
        return cast("dict[str, Any]", json.load(member))


def paired_library(browsers: list[str], floor: str) -> tuple[str, str, str] | None:
    """Return the first of browsers a camoucat release pairs with, that release and its sha256.

    A camoucat release names its browser in camoucat_pin/browser-pin.json, the
    pin its launcher prefers; the newest stable one naming a browser is taken.
    Releases older than floor, the camoucat pinned now, are not read.
    A browser is published before its launcher, so the first may pair with none yet.
    """
    data = pypi("camoucat")
    lowest = _stable(floor) or ()
    versions = sorted(
        (v for v in cast("dict[str, Any]", data["releases"]) if _stable(v)),
        key=lambda v: _stable(v) or (),
        reverse=True,
    )
    found: dict[str, tuple[str, str]] = {}
    for version in versions:
        if (_stable(version) or ()) < lowest or browsers[0] in found:
            break
        # The release pinned now stays usable after a yank, so the run can keep it.
        entry = _find_sdist(
            cast("list[dict[str, Any]]", data["releases"][version]), exact_pin=version == floor
        )
        if entry is None:
            continue
        pin = _member_json(str(entry["url"]), f"camoucat-{version}/camoucat_pin/browser-pin.json")
        for browser in browsers:
            if pin.get("tag") == f"v{browser}":
                found.setdefault(browser, (version, str(entry["digests"]["sha256"])))
    for browser in browsers:
        if browser in found:
            return browser, *found[browser]
    return None


def pinned_release(name: str, version: str) -> tuple[dict[str, Any], dict[str, Any]]:
    """Return PyPI's JSON for one release and its sdist entry."""
    release = pypi(name, version)
    return release, sdist(cast("list[dict[str, Any]]", release["urls"]))


def newest_below(name: str, ceiling: tuple[int, ...]) -> tuple[str, str]:
    """Return the newest stable release below ceiling and its sdist sha256."""
    data = pypi(name)
    candidates: list[tuple[tuple[int, ...], str, dict[str, Any]]] = []
    for version, files in cast("dict[str, list[dict[str, Any]]]", data["releases"]).items():
        parsed = _stable(version)
        if parsed is None or parsed >= ceiling:
            continue
        entry = _find_sdist(files)
        if entry is not None:
            candidates.append((parsed, version, entry))
    if not candidates:
        msg = f"No stable {name} release with a source distribution below {ceiling}"
        raise RuntimeError(msg)
    _, version, entry = max(candidates, key=lambda item: item[0])
    return version, str(entry["digests"]["sha256"])


def parse_args() -> argparse.Namespace:
    """Parse command-line arguments."""
    parser = argparse.ArgumentParser()
    # Every run re-reads every pin; --force is accepted for the updaters' shared interface.
    parser.add_argument("--force", action="store_true", help="no effect")
    return parser.parse_args()


def main() -> None:
    """Update the browser, camoucat, the camoucore it pins, fpgen and its model pin."""
    parse_args()
    data = load_hashes(HASHES_FILE)
    current = str(data["version"])
    latest, digest = latest_release()
    print(f"Current: {current}")
    print(f"Latest:  {latest}")
    paired = paired_library(list(dict.fromkeys((latest, current))), str(data["libraryVersion"]))
    if paired is None:
        msg = f"No camoucat release at or above {data['libraryVersion']} pairs with {current}"
        raise RuntimeError(msg)
    browser, library, library_digest = paired
    if browser != latest:
        print(f"No camoucat launcher on PyPI pairs with browser {latest} yet; keeping {current}")
    core = _exact_pin(pypi("camoucat", library), "camoucore")
    core_release, core_sdist = pinned_release("camoucore", core)
    model = _member_json(str(core_sdist["url"]), f"camoucore-{core}/core/src/fpgen-model.json")
    model_url = str(model["url"])
    if not MODEL_URL.fullmatch(model_url):
        msg = f"Unexpected fpgen model URL: {model_url}"
        raise RuntimeError(msg)
    myuri = _exact_pin(core_release, "myuri")
    _, myuri_sdist = pinned_release("myuri", myuri)
    cursory, cursory_digest = newest_below("cursory", CURSORY_CEILING)
    fpgen, fpgen_digest = newest_below("fpgen", FPGEN_CEILING)
    updated = {
        "version": browser,
        "srcHash": sri(digest) if browser == latest else data["srcHash"],
        "libraryVersion": library,
        "libraryHash": sri(library_digest),
        "coreVersion": core,
        "coreHash": sri(str(core_sdist["digests"]["sha256"])),
        "myuriVersion": myuri,
        "myuriHash": sri(str(myuri_sdist["digests"]["sha256"])),
        "cursoryVersion": cursory,
        "cursoryHash": sri(cursory_digest),
        "fpgenVersion": fpgen,
        "fpgenHash": sri(fpgen_digest),
        "modelUrl": model_url,
        "modelHash": sri(str(model["sha256"])),
    }
    if updated == data:
        print(f"{HASHES_FILE.relative_to(FLAKE_ROOT)} already matches {browser}")
        return
    save_hashes(HASHES_FILE, updated)
    print(
        f"Updated {HASHES_FILE.relative_to(FLAKE_ROOT)} to {browser} "
        f"(camoucat {library}, camoucore {core})"
    )


if __name__ == "__main__":
    main()
