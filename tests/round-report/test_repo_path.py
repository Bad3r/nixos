# Copyright (c) 2026 Bad3r
# ruff: noqa: PT009, PT027 -- unittest also checks these assertions under python -O.
"""Check that repo_path in round-report.py refuses paths that escape the repository root.

ROUND_REPORT is the script, REPO the repository and ROUND_REPORT_SCRATCH the hook's
scratch folder; run.sh sets all three.
"""

import importlib.util
import os
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("round_report", os.environ["ROUND_REPORT"])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
TOP = Path(os.environ["REPO"])


class RepoPath(unittest.TestCase):
    """Resolve names from the hook's payloads against a repository and against /."""

    def test_accepts_paths_inside(self) -> None:
        """Paths below the root come back joined to it."""
        self.assertEqual(mod.repo_path(TOP, "a/b.txt"), TOP / "a/b.txt")
        self.assertEqual(mod.repo_path(TOP, "nested-bad/"), TOP / "nested-bad")
        self.assertEqual(mod.repo_path(Path("/"), "a/b.txt"), Path("/a/b.txt"))

    def test_refuses_paths_outside(self) -> None:
        """Parents, siblings with the same prefix, absolute paths and the root are errors."""
        for bad in ("../escape", f"../{TOP.name}-evil/x", "/etc/passwd", ".", "..", ""):
            with self.subTest(bad), self.assertRaises(ValueError):
                mod.repo_path(TOP, bad)
        for bad in (".", "..", ""):
            with self.subTest(root=bad), self.assertRaises(ValueError):
                mod.repo_path(Path("/"), bad)


if __name__ == "__main__":
    unittest.main()
