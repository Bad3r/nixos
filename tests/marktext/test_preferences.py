# Copyright (c) 2026 Bad3r
# ruff: noqa: PT009 -- these regressions run with the standard library's unittest.
"""Exercise MarkText's preferences merge on a private configuration directory."""

import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HELPER = Path(__file__).resolve().parents[2] / "modules/apps/marktext/_apply-settings.py"


class PreferencesTest(unittest.TestCase):
    """Verify that applying managed keys preserves user-owned state."""

    def test_missing_symlink_target(self) -> None:
        """Keep the link on initial creation and merge subsequent changes at its target."""
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp)
            prefs = config / "preferences.json"
            target = config / "shared" / "settings.json"
            prefs.symlink_to(target.relative_to(config))
            managed = config / "managed.json"
            managed.write_text('{"theme":"dark"}')

            command = [sys.executable, "-I", HELPER, config, managed]
            result = subprocess.run(command, capture_output=True, check=False)
            self.assertNotEqual(result.returncode, 0)
            self.assertTrue(prefs.is_symlink())
            self.assertFalse(target.parent.exists())

            target.parent.mkdir()
            subprocess.run(command, check=True)
            self.assertTrue(prefs.is_symlink())
            self.assertEqual(json.loads(target.read_bytes()), {"theme": "dark"})
            self.assertEqual(target.stat().st_mode & 0o777, 0o600)

            target.write_text('{"zoom":2,"theme":"light"}')
            subprocess.run(command, check=True)
            self.assertTrue(prefs.samefile(target))
            self.assertEqual(json.loads(target.read_bytes()), {"zoom": 2, "theme": "dark"})

    def test_unmanaged_string_with_unpaired_surrogate(self) -> None:
        """Round-trip an escaped UTF-16 code unit as emitted by JSON.stringify."""
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp)
            prefs = config / "preferences.json"
            managed = config / "managed.json"
            managed.write_text('{"theme":"dark"}')
            original = {"theme": "light", "custom": ["\ud800", "📁", "café"]}
            prefs.write_text(json.dumps(original))
            prefs.chmod(0o640)

            for _ in range(2):
                subprocess.run([sys.executable, "-I", HELPER, config, managed], check=True)
                self.assertEqual(json.loads(prefs.read_bytes()), {**original, "theme": "dark"})
                self.assertEqual(prefs.stat().st_mode & 0o777, 0o640)
                self.assertEqual(list(config.glob("*.hm.bk")), [])

    def test_save_during_the_replacement(self) -> None:
        """Keep what MarkText saves between the last read and the replacement, or the way back."""
        spec = importlib.util.spec_from_file_location("apply_settings", HELPER)
        assert spec is not None  # noqa: S101
        assert spec.loader is not None  # noqa: S101
        helper = importlib.util.module_from_spec(spec)
        self.enterContext(mock.patch.dict(sys.modules, apply_settings=helper))
        spec.loader.exec_module(helper)
        exchange = helper.exchange
        for before in ('{"zoom":1}', "broken"):
            for zooms in ([2], [2, 3], [2, 3, 4], [2, 3, 2]):
                with self.subTest(before=before, zooms=zooms), tempfile.TemporaryDirectory() as tmp:
                    prefs = Path(tmp) / "preferences.json"
                    prefs.write_text(before)
                    saves = [f'{{"zoom":{zoom}}}' for zoom in reversed(zooms)]

                    def save_first(
                        *paths: Path, prefs: Path = prefs, saves: list[str] = saves
                    ) -> None:
                        if saves:
                            saved = prefs.with_name("saved")
                            saved.write_text(saves.pop())
                            saved.replace(prefs)
                        exchange(*paths)

                    managed = {"theme": "dark"}
                    with mock.patch.object(helper, "exchange", save_first):
                        self.assertEqual(helper.merge_preferences(prefs, prefs, managed), 0)
                    self.assertEqual(saves, [])
                    self.assertEqual(
                        json.loads(prefs.read_bytes()), {"zoom": zooms[-1], "theme": "dark"}
                    )
                    self.assertEqual(list(prefs.parent.iterdir()), [prefs])

    def test_broken_file_is_kept(self) -> None:
        """Move a file that is no JSON to a backup."""
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp)
            prefs = config / "preferences.json"
            prefs.write_text("broken")
            managed = config / "managed.json"
            managed.write_text('{"theme":"dark"}')
            subprocess.run([sys.executable, "-I", HELPER, config, managed], check=True)
            self.assertEqual(json.loads(prefs.read_bytes()), {"theme": "dark"})
            (backup,) = config.glob("*.hm.bk")
            self.assertEqual(backup.read_text(), "broken")
            self.assertEqual(len(list(config.iterdir())), 3)


if __name__ == "__main__":
    unittest.main()
