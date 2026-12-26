# Copyright (c) 2026 Bad3r
# ruff: noqa: PT009 -- these regressions run with the standard library's unittest.
"""Check the MetaMode that a mode change assigns, with a stand-in for nvidia-settings."""

import importlib.util
import sys
import unittest
from pathlib import Path
from unittest import mock

HELPER = Path(__file__).resolve().parents[2] / "modules/apps/i3wm/_display-hotplug.py"
GSYNC = "AllowGSYNCCompatible=On"
VIEW = "ViewPortIn=2560x1440, ViewPortOut=2560x1440+0+0"


class MetaModeTest(unittest.TestCase):
    """A mode change keeps the settings that do not depend on it."""

    def setUp(self) -> None:
        """Load the script, whose file name is no module name."""
        spec = importlib.util.spec_from_file_location("display_hotplug", HELPER)
        assert spec is not None  # noqa: S101
        assert spec.loader is not None  # noqa: S101
        self.helper = importlib.util.module_from_spec(spec)
        self.enterContext(mock.patch.dict(sys.modules, display_hotplug=self.helper))
        spec.loader.exec_module(self.helper)

    def assigned(self, metamode: str, mode: str | None) -> str | None:
        """Return the MetaMode assigned to DP-0, or None without an assignment."""
        assignments = []

        def nvidia_settings(_program: str, *args: str) -> str:
            if args[0] == "--assign":
                assignments.append(args[1].removeprefix("CurrentMetaMode="))
            return {
                "CurrentMetaMode": f"id=50, switchable=no, source=nv-control :: {metamode}\n",
                "dpys": "    [0] host:0[dpy:0] (HDMI-0)\n    [1] host:0[dpy:1] (DP-0)\n",
            }.get(args[-1], "")

        with mock.patch.object(self.helper, "run_nvidia_settings", nvidia_settings):
            self.helper.set_metamode("nvidia-settings", "DP-0", mode)
        return assignments[0] if assignments else None

    def test_a_new_rate_keeps_every_setting(self) -> None:
        """The resolution stays, so its sizes still fit."""
        rest = f"@1440x2560 +1920+0 {{Rotation=left, {VIEW}, {GSYNC}}}"
        other = f"DPY-0: 1920x1080_60 +0+0 {{{GSYNC}}}"
        self.assertEqual(
            self.assigned(f"{other}, DPY-1: 2560x1440_60 {rest}", "2560x1440_144"),
            f"{other}, DPY-1: 2560x1440_144 {rest}",
        )

    def test_a_new_resolution_drops_only_the_old_sizes(self) -> None:
        """The driver scales or pans to a size that stays from the old resolution."""
        for before, after in {
            f"{{Rotation=left, {VIEW}, {GSYNC}}}": f"{{Rotation=left, {GSYNC}}}",
            f"{{{VIEW}, Rotation=left}}": f"{{Rotation=left, {GSYNC}}}",
            f"{{Rotation=left, {VIEW}}}": f"{{Rotation=left, {GSYNC}}}",
            f"{{{VIEW}}}": f"{{{GSYNC}}}",
            f"{{Transform=(1.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,1.0), {VIEW}, {GSYNC}}}": (
                f"{{Transform=(1.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,1.0), {GSYNC}}}"
            ),
        }.items():
            with self.subTest(before=before):
                self.assertEqual(
                    self.assigned(
                        f"DPY-1: 2560x1440_60 @2560x1440 +1920+0 {before}", "3840x2160_144"
                    ),
                    f"DPY-1: 3840x2160_144 +1920+0 {after}",
                )

    def test_a_display_without_a_mode_gets_one(self) -> None:
        """It is off, or the MetaMode does not name it."""
        wanted = f"DPY-1: 2560x1440_144 +0+0 {{{GSYNC}}}"
        for metamode in ("NULL", "DPY-1: NULL"):
            with self.subTest(metamode=metamode):
                self.assertEqual(self.assigned(metamode, "2560x1440_144"), wanted)

    def test_an_unchanged_mode_only_gains_gsync(self) -> None:
        """Nothing is assigned when that is set already."""
        entry = "DPY-1: 2560x1440_144 @2560x1440 +0+0 {Rotation=left"
        for mode in ("2560x1440_144", None):
            self.assertEqual(self.assigned(f"{entry}}}", mode), f"{entry}, {GSYNC}}}")
            self.assertIsNone(self.assigned(f"{entry}, {GSYNC}}}", mode))


if __name__ == "__main__":
    unittest.main()
