# Copyright (c) 2026 Bad3r
# ruff: noqa: PT009 -- this standalone suite uses unittest.
"""Exercise the kernel report against disposable generation links."""

import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from typing import Any

SCRIPT = Path(__file__).resolve().parents[2] / "scripts/check-kernel-reboot-required.sh"


class KernelReportTest(unittest.TestCase):
    """Compare controlled image and release targets for two generations."""

    def setUp(self) -> None:
        """Create two generation roots which reference shared kernel artifacts."""
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        # Redirect only the fixed /run paths. Keep the host generations out of the fixture.
        self.script = self.root / SCRIPT.name
        self.script.write_text(SCRIPT.read_text().replace("/run/", "./run/"))
        (self.root / "run").mkdir()
        self.modules = self.root / "modules/lib/modules"
        self.modules.mkdir(parents=True)
        for label in ("current", "booted"):
            generation = self.root / label
            generation.mkdir()
            (self.root / f"run/{label}-system").symlink_to(generation)
            (generation / "kernel").symlink_to(self.root / "image")
            (generation / "kernel-modules").symlink_to(self.root / "modules")

    def report(self) -> tuple[int, dict[str, Any]]:
        """Return the exit status and the JSON a caller actually receives."""
        result = subprocess.run(
            ["bash", self.script, "--json"],
            cwd=self.root,
            capture_output=True,
            text=True,
            check=False,
        )
        return result.returncode, json.loads(result.stdout)

    def test_missing_image(self) -> None:
        """A common missing target is an error until the image exists."""
        (self.modules / "6.12").mkdir()
        rc, report = self.report()
        self.assertEqual((rc, report["reboot_required"]), (2, None))
        self.assertIn("kernel", report["error"])
        (self.root / "image").touch()
        rc, report = self.report()
        self.assertEqual((rc, report["reboot_required"]), (0, False))

    def test_symlinked_release(self) -> None:
        """Only entries resolving to directories supply release names."""
        (self.root / "image").touch()
        target = self.root / "release-tree"
        target.mkdir()
        (self.modules / "6.12").symlink_to(target)
        (self.modules / "unrelated-file").touch()
        (self.modules / "dangling").symlink_to(self.root / "absent")
        rc, report = self.report()
        self.assertEqual((rc, report["reboot_required"]), (0, False))
        for generation in ("activated", "booted"):
            self.assertEqual(report[generation]["kernel_releases"], ["6.12"])

    def test_symlinked_modules_root(self) -> None:
        """A linked modules directory is searched through its target."""
        (self.root / "image").touch()
        target = self.root / "module-tree"
        (target / "6.12").mkdir(parents=True)
        self.modules.rmdir()
        self.modules.symlink_to(target)
        rc, report = self.report()
        self.assertEqual((rc, report["reboot_required"]), (0, False))


if __name__ == "__main__":
    unittest.main()
