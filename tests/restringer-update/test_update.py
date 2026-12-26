# Copyright (c) 2026 Bad3r
"""Tests for packages/restringer/update.py."""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from typing import TYPE_CHECKING, Any
from unittest import mock

if TYPE_CHECKING:
    from types import ModuleType

REPO_ROOT = Path(__file__).resolve().parents[2]
FILES = (
    "packages/restringer/update.py",
    "packages/restringer/default.nix",
    "scripts/updater_bootstrap.py",
)
BASE_PIN: dict[str, Any] = {
    "version": "2.1.0",
    "srcHash": "sha256-oldsrc",
    "npmDepsHash": "sha256-oldnpm",
    "isolatedVmVersion": "5.0.4",
    "isolatedVmNodeAbi": "node-v127",
    "isolatedVmPlatform": "linux-x64",
    "isolatedVmPrebuildHash": "sha256-oldprebuild",
}


class RestringerUpdateTest(unittest.TestCase):
    """isolatedVmPrebuildHash recalculation in packages/restringer/update.py."""

    def setUp(self) -> None:
        """Copy the updater and its helpers into a temporary checkout."""
        directory = tempfile.TemporaryDirectory(prefix="restringer-update-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        (self.root / "flake.nix").write_text("", encoding="utf-8")
        for rel in FILES:
            dest = self.root / rel
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(REPO_ROOT / rel, dest)
        shutil.copytree(REPO_ROOT / "scripts" / "updater", self.root / "scripts" / "updater")
        self.hashes = self.root / "packages" / "restringer" / "hashes.json"

    def _expect_equal(self, actual: Any, expected: Any, label: str) -> None:  # noqa: ANN401
        if actual != expected:
            self.fail(f"{label}: expected {expected!r}, got {actual!r}")

    def _load(self) -> ModuleType:
        """Import the copied update.py as a fresh module."""
        path = self.root / "packages" / "restringer" / "update.py"
        spec = importlib.util.spec_from_file_location(f"restringer_update_{id(self)}", path)
        if spec is None or spec.loader is None:
            self.fail("update.py did not load")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module

    def _run(
        self,
        initial: dict[str, Any],
        *,
        latest: str = "2.1.0",
        argv: list[str] | None = None,
    ) -> tuple[dict[str, Any], list[str]]:
        """Run main() with stubbed network and Nix calls."""
        self.hashes.write_text(json.dumps(initial), encoding="utf-8")
        module = self._load()
        calls: list[str] = []

        def fake_url_hash(url: str, *, unpack: bool = False) -> str:
            _ = unpack
            calls.append(url)
            return "sha256-newprebuild" if "isolated-vm" in url else "sha256-newsrc"

        with (
            mock.patch.object(module, "latest_version", return_value=latest),
            mock.patch.object(module, "upstream_isolated_vm_version", return_value="5.0.4"),
            mock.patch.object(module, "calculate_url_hash", fake_url_hash),
            mock.patch.object(module, "calculate_dependency_hash", return_value="sha256-newnpm"),
            mock.patch.object(sys, "argv", ["update.py", *(argv or [])]),
            contextlib.redirect_stdout(io.StringIO()),
        ):
            module.main()
        return json.loads(self.hashes.read_text(encoding="utf-8")), calls

    def test_force_recalculates_prebuild_hash_when_native_pins_unchanged(self) -> None:
        """--force refreshes isolatedVmPrebuildHash even if native pins match."""
        updated, calls = self._run(BASE_PIN, argv=["--force"])
        self._expect_equal(updated["isolatedVmPrebuildHash"], "sha256-newprebuild", "prebuild hash")
        if not any("isolated-vm" in url for url in calls):
            self.fail(f"Expected prebuild URL hash call, got {calls!r}")

    def test_missing_or_empty_prebuild_hash_is_calculated(self) -> None:
        """Missing or empty isolatedVmPrebuildHash is fetched instead of raising KeyError."""
        without_key = {k: v for k, v in BASE_PIN.items() if k != "isolatedVmPrebuildHash"}
        empty_key = {**BASE_PIN, "isolatedVmPrebuildHash": ""}
        for label, initial in (("missing", without_key), ("empty", empty_key)):
            for latest in ("2.1.0", "2.2.0"):
                with self.subTest(case=label, latest=latest):
                    updated, calls = self._run(initial, latest=latest)
                    self._expect_equal(
                        updated["isolatedVmPrebuildHash"],
                        "sha256-newprebuild",
                        f"{label} prebuild hash",
                    )
                    if not any("isolated-vm" in url for url in calls):
                        self.fail(f"{label}: expected prebuild URL hash call, got {calls!r}")

    def test_version_bump_reuses_existing_prebuild_hash_without_force(self) -> None:
        """A non-forced version bump reuses isolatedVmPrebuildHash when native pins match."""
        updated, calls = self._run(BASE_PIN, latest="2.2.0")
        self._expect_equal(updated["isolatedVmPrebuildHash"], "sha256-oldprebuild", "prebuild hash")
        if any("isolated-vm" in url for url in calls):
            self.fail(f"Unexpected prebuild URL hash call: {calls!r}")


if __name__ == "__main__":
    unittest.main()
