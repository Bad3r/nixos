#!/usr/bin/env nix-shell
#! nix-shell -i python3 --packages python3
# Copyright (c) 2026 Bad3r

"""Update script for litert-lm: its wheels, the NVIDIA SDK and the NVIDIA wheels that SDK pins."""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path
from typing import Any, cast

PACKAGE_NAME = "litert-lm"
SDK = "ai-edge-litert-sdk-nvidia"
PREBUILTS = "nvidiaPrebuiltsHash"


SCRIPTS_DIR = Path(__file__).resolve().parent.parent.parent / "scripts"
sys.path.insert(0, str(SCRIPTS_DIR))

from updater_bootstrap import bootstrap, host_package_attr  # noqa: E402

FLAKE_ROOT, PACKAGE_DIR = bootstrap(__file__, PACKAGE_NAME)
HASHES_FILE = PACKAGE_DIR / "hashes.json"

from updater import (  # noqa: E402
    calculate_dependency_hash,
    fetch_json,
    load_hashes,
    save_hashes,
)
from updater.hash import hex_to_sri  # noqa: E402


def release(name: str, version: str | None = None) -> dict[str, Any]:
    """Return PyPI's JSON for a project's latest stable release, or for the named one."""
    path = name if version is None else f"{name}/{version}"
    data = cast("dict[str, Any]", fetch_json(f"https://pypi.org/pypi/{path}/json"))
    found = str(data["info"]["version"])
    if not re.fullmatch(r"\d+(\.\d+)+", found):
        msg = f"{name} {found} is not a stable release"
        raise RuntimeError(msg)
    return data


def pinned_version(parent: dict[str, Any], name: str) -> str:
    """Return the version a release's requirements pin name to with ==."""
    for requirement in cast("list[str]", parent["info"]["requires_dist"] or []):
        match = re.match(rf"{re.escape(name)}\s*==\s*([0-9.]+)\s*(;|$)", requirement)
        if match is not None:
            return match.group(1)
    info = parent["info"]
    msg = f"{info['name']} {info['version']} pins no exact {name}; default.nix needs a change"
    raise RuntimeError(msg)


def pin(data: dict[str, Any], filename: str) -> dict[str, str]:
    """Return the pin for the one file of a release whose name matches filename."""
    files = [
        entry
        for entry in cast("list[dict[str, Any]]", data["urls"])
        if re.fullmatch(filename, str(entry["filename"])) and not entry["yanked"]
    ]
    if len(files) != 1:
        info = data["info"]
        msg = f"{info['name']} {info['version']}: {len(files)} files match {filename}"
        raise RuntimeError(msg)
    return {
        "version": str(data["info"]["version"]),
        "url": str(files[0]["url"]),
        "hash": hex_to_sri(str(files[0]["digests"]["sha256"])),
    }


def latest_pins() -> dict[str, Any]:
    """Return the newest litert-lm and NVIDIA SDK with the exact versions each one requires.

    The newest TensorRT-RTX and CUDA wheels are not taken: the SDK's prebuilt
    libraries are built against the versions its metadata names.
    """
    any_wheel = r".*-py3-none-any\.whl"
    linux_wheel = r".*-manylinux[^-]*_x86_64\.whl"
    app = release(PACKAGE_NAME)
    sdk = release(SDK)
    pins = {PACKAGE_NAME: pin(app, any_wheel)}
    for parent, name, filename in (
        (app, "litert-lm-api", linux_wheel),
        (app, "litert-lm-builder", any_wheel),
        (sdk, "nvidia-cuda-runtime-cu12", linux_wheel),
        (sdk, "tensorrt-rtx-cu12-libs", linux_wheel),
    ):
        pins[name] = pin(release(name, pinned_version(parent, name)), filename)
    pins[SDK] = pin(sdk, r".*\.tar\.gz")
    return pins


def main() -> None:
    """Update every pin, and the prebuilt archive's hash when the SDK moves."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--force",
        action="store_true",
        help="recalculate the prebuilt archive's hash even when the SDK is unchanged",
    )
    args = parser.parse_args()

    before = HASHES_FILE.read_text()
    current = load_hashes(HASHES_FILE)
    latest = latest_pins()
    for name, new in latest.items():
        print(f"{name}: {current[name]['version']} -> {new['version']}")

    data = {name: latest.get(name, value) for name, value in current.items()}
    if data == current and not args.force:
        print("Already up to date")
        return

    if args.force or data[SDK] != current[SDK]:
        attr = f"{host_package_attr(FLAKE_ROOT, PACKAGE_NAME)}.nvidiaPrebuilts"
        try:
            data[PREBUILTS] = calculate_dependency_hash(attr, PREBUILTS, HASHES_FILE, data)
        except BaseException:
            HASHES_FILE.write_text(before)
            raise
    save_hashes(HASHES_FILE, data)
    print(f"Updated {HASHES_FILE.relative_to(FLAKE_ROOT)}")


if __name__ == "__main__":
    main()
