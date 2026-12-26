# Copyright (c) 2026 Bad3r
# ruff: noqa: PT009, PT027 -- this standalone suite uses unittest.
"""Keep the vendored sources and their shared pin file consistent on failed updates."""

import importlib.util
import json
import os
import shutil
import signal
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

SOURCE = Path(
    sys.argv.pop(1)
    if len(sys.argv) > 1 and not sys.argv[1].startswith("-")
    else Path(__file__).resolve().parents[2]
)
DATE = "2026-01-01T00:00:00Z"


def source(name: str) -> str:
    """Build a userscript whose metadata identifies its contents."""
    return f"// ==UserScript==\n// @name {name}\n// ==/UserScript==\n"


class GeckoUpdateTest(unittest.TestCase):
    """Exercise the updater entry point with two pins and offline upstream responses."""

    def setUp(self) -> None:
        """Start with a consistent pair of vendored files."""
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        checkout = Path(scratch.name) / "checkout"
        (checkout / "scripts").mkdir(parents=True)
        (checkout / "flake.nix").write_text("")
        script = checkout / "scripts/update-gecko-userscripts.py"
        shutil.copy(SOURCE / "scripts/update-gecko-userscripts.py", script)
        shutil.copytree(SOURCE / "scripts/updater", checkout / "scripts/updater")
        self.root = Path(scratch.name) / "work"
        self.root.mkdir()
        self.pins = self.root / "pins.json"
        self.enterContext(patch.object(sys, "path", list(sys.path)))
        spec = importlib.util.spec_from_file_location("gecko_update", script)
        if spec is None or spec.loader is None:
            self.fail("could not load updater")
        self.updater = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.updater)
        self.enterContext(patch.object(self.updater, "PINS_FILE", self.pins))

        pins = {}
        for name in ("first", "second"):
            filename = f"{name}.js"
            old = source(f"old-{name}")
            pins[name] = {
                "repo": "owner/repo",
                "branch": "main",
                "path": filename,
                "sourceFile": filename,
                "meta": self.updater.parse_userscript_meta(old),
                "updatedAt": 0,
            }
            (self.root / filename).write_text(old)
        self.pins.write_text(json.dumps(pins))
        self.before = self.snapshot()
        self.commit = self.enterContext(patch.object(self.updater, "github_path_commit"))
        self.commit.return_value = {"sha": "fixture", "commit": {"author": {"date": DATE}}}
        self.enterContext(
            patch.object(self.updater, "fetch_text", side_effect=lambda url: source(Path(url).stem))
        )

    def snapshot(self) -> dict[str, bytes]:
        """Read every published file, including the exact bytes of the original JSON."""
        return {p.name: p.read_bytes() for p in self.root.iterdir()}

    def test_later_bad_date(self) -> None:
        """Failure validating a second pin preserves both old sources."""
        self.commit.side_effect = [
            self.commit.return_value,
            {"sha": "fixture", "commit": {"author": {"date": "invalid"}}},
        ]
        with self.assertRaises(ValueError):
            self.updater.main()
        self.assertEqual(self.snapshot(), self.before)

    def test_partial_pin_write(self) -> None:
        """A failed JSON write leaves every published byte intact."""

        def fail_save(path: Path, _pins: object) -> None:
            path.write_bytes(b"{")
            raise OSError

        with patch.object(self.updater, "save_hashes", fail_save), self.assertRaises(OSError):
            self.updater.main()
        self.assertEqual(self.snapshot(), self.before)

    def test_failed_rollback_retains_original(self) -> None:
        """If the filesystem also refuses restoration, keep the backup and name its location."""
        replace = Path.replace

        def fail_pin_and_restore(staged: Path, dest: Path) -> Path:
            if dest == self.pins or (staged.name == dest.name == "first.js"):
                raise OSError
            return replace(staged, dest)

        with patch.object(Path, "replace", fail_pin_and_restore), self.assertRaises(OSError) as err:
            self.updater.main()
        (stage,) = (entry for entry in self.root.iterdir() if entry.is_dir())
        self.assertIn(str(stage), " ".join(err.exception.__notes__))
        (original,) = stage.rglob("first.js")
        self.assertEqual(original.read_bytes(), self.before["first.js"])
        self.assertEqual(self.pins.read_bytes(), self.before["pins.json"])
        self.assertEqual((self.root / "second.js").read_bytes(), self.before["second.js"])

    def test_no_stage_directory_while_fetching(self) -> None:
        """A run killed during a fetch leaves nothing behind."""
        fetch = self.updater.fetch_text.side_effect

        def check(url: str) -> str:
            self.assertEqual(self.snapshot(), self.before)
            return fetch(url)

        self.updater.fetch_text.side_effect = check
        self.updater.main()
        self.assertEqual(self.updater.fetch_text.call_count, 2)

    def test_signal_waits_for_publication(self) -> None:
        """A signal between two replacements arrives once the files match again."""
        replace = Path.replace

        def interrupt(staged: Path, dest: Path) -> Path:
            result = replace(staged, dest)
            if dest.name == "first.js":
                os.kill(os.getpid(), signal.SIGINT)
            return result

        with patch.object(Path, "replace", interrupt), self.assertRaises(KeyboardInterrupt):
            self.updater.main()
        self.assertEqual(sorted(self.snapshot()), sorted(self.before))
        for name, pin in json.loads(self.pins.read_bytes()).items():
            self.assertEqual((self.root / pin["sourceFile"]).read_text(), source(name))
            self.assertEqual(pin["meta"]["name"], name)

    def test_publish_failure_and_retry(self) -> None:
        """Roll back an existing source and a newly created source when pin publication fails."""
        (self.root / "second.js").unlink()
        before = self.snapshot()
        replace = Path.replace

        def fail_pin(staged: Path, dest: Path) -> Path:
            if dest == self.pins:
                raise OSError
            return replace(staged, dest)

        with patch.object(Path, "replace", fail_pin), self.assertRaises(OSError):
            self.updater.main()
        self.assertEqual(self.snapshot(), before)
        self.updater.main()
        pins = json.loads(self.pins.read_bytes())
        for name, pin in pins.items():
            code = (self.root / pin["sourceFile"]).read_text()
            self.assertEqual(code, source(name))
            self.assertEqual(pin["meta"], self.updater.parse_userscript_meta(code))
            self.assertEqual(pin["updatedAt"], 1767225600000)
        inodes = {path: path.stat().st_ino for path in self.root.iterdir()}
        self.updater.main()
        self.assertEqual(inodes, {path: path.stat().st_ino for path in self.root.iterdir()})


if __name__ == "__main__":
    unittest.main()
