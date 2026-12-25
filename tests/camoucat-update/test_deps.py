"""hashes.json keeps its contents when a dependency hash cannot be calculated."""

from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(sys.argv.pop(1)).resolve() / "scripts"))

from updater import calculate_dependency_hash, load_hashes  # noqa: E402
from updater.hash import DUMMY_SHA256_HASH  # noqa: E402
from updater.nix import NixCommandError  # noqa: E402

BEFORE = '{\n\t"version": "1.0",\n\t"vendorHash": "sha256-old"\n}\n'
FOUND = "sha256-" + "B" * 43 + "="


class DependencyHashTest(unittest.TestCase):
    """calculate_dependency_hash with a stubbed Nix build."""

    def setUp(self) -> None:
        """Create a hashes.json with the old version."""
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.hashes = Path(directory.name) / "hashes.json"
        self.hashes.write_text(BEFORE)

    def calculate(self, error: BaseException) -> str:
        """Update to 2.0 with a build that raises error."""

        def build(*_args: object, **_kwargs: object) -> None:
            during = load_hashes(self.hashes)
            self.assertEqual(during, {"version": "2.0", "vendorHash": DUMMY_SHA256_HASH})
            raise error

        with mock.patch("updater.deps.nix_build", build):
            data = {"version": "2.0", "vendorHash": "sha256-old"}
            return calculate_dependency_hash(".#x", "vendorHash", self.hashes, data)

    def test_returns_the_hash(self) -> None:
        """The hash comes from the build error."""
        error = NixCommandError(f"specified: {DUMMY_SHA256_HASH}\n     got:    {FOUND}")
        self.assertEqual(self.calculate(error), FOUND)
        self.assertEqual(self.hashes.read_text(), BEFORE)

    def test_other_failures_restore_the_file(self) -> None:
        """Neither a failed download nor Ctrl-C leaves the new version behind."""
        for error, raised in (
            (NixCommandError("HTTP error 503"), ValueError),
            (KeyboardInterrupt(), KeyboardInterrupt),
        ):
            with self.subTest(raised=raised), self.assertRaises(raised):
                self.calculate(error)
            self.assertEqual(self.hashes.read_text(), BEFORE)


if __name__ == "__main__":
    unittest.main()
