# Copyright (c) 2026 Bad3r
# ruff: noqa: PT009 -- unittest also checks these assertions under python -O.
"""Exercise overlapping saves to a single plaintext URL catalog."""

import os
import select
import subprocess
import sys
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

from ruamel.yaml import YAML

EDITOR = Path(__file__).resolve().parents[2] / "scripts/url-catalog-add.py"


def _answers(title: str) -> str:
    return f"{title}\n\nDescription\nexample.org\n\n\n\n\n\n\n"


class OverlappingEdits(unittest.TestCase):
    """Save a second entry while the first editor displays its preview."""

    def _check_edits(self, first: str, second: str) -> tuple[list[str], int, bytes]:
        with TemporaryDirectory() as tmp:
            path = Path(tmp) / "catalog.yaml"
            path.write_text("owner: fixture\nentries: [{id: original}]\n")
            cmd = [sys.executable, str(EDITOR), str(path)]
            with subprocess.Popen(
                cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE
            ) as pending:
                try:
                    # The preview is complete and the first editor is waiting to save.
                    pending.stdin.write(_answers(first).encode())
                    pending.stdin.flush()
                    output = bytearray()
                    while not output.endswith(b"Append this entry [Y/n]: "):
                        ready, _, _ = select.select([pending.stdout], [], [], 10)
                        self.assertTrue(ready, output.decode())
                        chunk = os.read(pending.stdout.fileno(), 4096)
                        self.assertTrue(chunk, output.decode())
                        output.extend(chunk)
                    subprocess.run(
                        [*cmd, "--no-confirm"],
                        input=_answers(second),
                        text=True,
                        capture_output=True,
                        check=True,
                        timeout=10,
                    )
                    saved = path.read_bytes()
                    _, err = pending.communicate(b"y\n", timeout=10)
                finally:
                    pending.kill()
            data = YAML(typ="safe").load(path.read_text())
            self.assertEqual(data["owner"], "fixture")
            if pending.returncode:
                self.assertEqual(path.read_bytes(), saved)
            return [entry["id"] for entry in data["entries"]], pending.returncode, err

    def test_distinct_appends_survive(self) -> None:
        """Both successful saves remain visible on reopening the catalog."""
        ids, rc, err = self._check_edits("First", "Second")
        self.assertEqual(rc, 0, err)
        self.assertEqual(ids, ["original", "second", "first"])

    def test_id_taken_during_preview(self) -> None:
        """The losing editor reports the duplicate and preserves the first save."""
        ids, rc, err = self._check_edits("Same", "SAME")
        self.assertNotEqual(rc, 0)
        self.assertIn(b"same", err)
        self.assertEqual(ids, ["original", "same"])


if __name__ == "__main__":
    unittest.main()
