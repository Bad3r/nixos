# Copyright (c) 2026 Bad3r
# ruff: noqa: PT009 -- unittest also checks these assertions under python -O.
"""Check recovery after a short write to the USBGuard policy editor's input."""

import errno
import os
import resource
import subprocess
import sys
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

EDITOR = Path(__file__).resolve().parents[2] / "scripts/usbguard-ensure-allow.py"


def _limit_output_file() -> None:
    resource.setrlimit(resource.RLIMIT_FSIZE, (512, 512))


class PolicyWrites(unittest.TestCase):
    """Edit a private fixture through the operator's symlink."""

    def test_retry_after_short_write(self) -> None:
        """Reopen the intact original after failure and retry the same edit twice."""
        with TemporaryDirectory() as tmp:
            path = Path(tmp) / "fixture.yaml"
            alias = path.with_name("editor-input")
            alias.symlink_to(path)
            original = b"usbguard:\n    fixture.rules: |\n" + b"        # fixture\n" * 50
            path.write_bytes(original)
            path.chmod(0o600)
            has_xattr = True
            try:
                os.setxattr(path, "user.fixture", b"preserve")
            except OSError as err:
                if err.errno not in {errno.EOPNOTSUPP, errno.ENOTSUP, errno.ENOSYS}:
                    raise
                has_xattr = False
            cmd = [
                sys.executable,
                str(EDITOR),
                "--id",
                "abcd:0001",
                "--name",
                "fixture",
                "--hash",
                "test",
                "--parent-hash",
                "parent",
                "--via-port",
                "1-1",
                "--interface",
                "03:01:01",
                str(alias),
            ]
            result = subprocess.run(
                cmd, capture_output=True, check=False, preexec_fn=_limit_output_file
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(path.read_bytes(), original)
            self.assertCountEqual(path.parent.iterdir(), [path, alias])
            subprocess.run(cmd, capture_output=True, check=True)
            updated = path.read_bytes()
            self.assertTrue(updated.startswith(original))
            self.assertIn(b"allow id abcd:0001", updated)
            self.assertTrue(alias.is_symlink())
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            if has_xattr:
                self.assertEqual(os.getxattr(path, "user.fixture"), b"preserve")
            subprocess.run(cmd, capture_output=True, check=True)
            self.assertEqual(path.read_bytes(), updated)
            path.write_bytes(original)
            other = path.with_name("second-name")
            other.hardlink_to(path)
            result = subprocess.run(cmd, capture_output=True, check=False)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(b"hard links", result.stderr)
            self.assertTrue(other.samefile(path))
            self.assertEqual(other.read_bytes(), original)


if __name__ == "__main__":
    unittest.main()
