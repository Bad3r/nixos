# Copyright (c) 2026 Bad3r
# ruff: noqa: PT009 -- these regressions run with the standard library's unittest.
"""Exercise MarkText's preferences merge on a private configuration directory."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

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


if __name__ == "__main__":
    unittest.main()
