# Copyright (c) 2026 Bad3r
"""hashes.json keeps its contents when a dependency hash cannot be calculated."""

from __future__ import annotations

import os
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any
from unittest import mock

from updater import calculate_dependency_hash, load_hashes, restored_on_error, save_hashes
from updater.hash import DUMMY_SHA256_HASH
from updater.nix import NixCommandError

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

    def test_a_failed_write_leaves_no_temporary_file(self) -> None:
        """A full disk keeps the old file and nothing else."""
        with (
            mock.patch("updater.hashes_file.os.replace", side_effect=OSError("disk full")),
            self.assertRaises(OSError),
        ):
            save_hashes(self.hashes, {"version": "2.0"})
        self.assertEqual(self.hashes.read_text(), BEFORE)
        self.assertEqual(list(self.hashes.parent.iterdir()), [self.hashes])

    def test_a_signal_restores_the_file(self) -> None:
        """SIGQUIT, SIGTERM and SIGHUP end the updater only after the file is back."""
        for signum in (signal.SIGQUIT, signal.SIGTERM, signal.SIGHUP):
            before = signal.getsignal(signum)

            def build(*_args: object, signum: int = signum, **_kwargs: object) -> None:
                signal.raise_signal(signum)

            with (
                self.subTest(signum=signum),
                mock.patch("updater.deps.nix_build", build),
                self.assertRaises(SystemExit) as raised,
            ):
                calculate_dependency_hash(".#x", "vendorHash", self.hashes, {"version": "2.0"})
            self.assertEqual(raised.exception.code, 128 + signum)
            self.assertEqual(self.hashes.read_text(), BEFORE)
            self.assertEqual(signal.getsignal(signum), before)

    def test_a_second_signal_does_not_stop_the_restore(self) -> None:
        """A hangup from both the kernel and the shell still restores the file."""
        replace = os.replace
        for first in (signal.SIGHUP, None):
            second = [signal.SIGHUP]

            def interrupted(*args: Any, second: Any = second) -> None:  # noqa: ANN401
                if second:
                    signal.raise_signal(second.pop())
                replace(*args)

            with (
                self.subTest(first=first),
                self.assertRaises(SystemExit),
                mock.patch("updater.hashes_file.os.replace", interrupted),
                restored_on_error(self.hashes),
            ):
                self.hashes.write_text("")
                if first is None:
                    raise ValueError
                signal.raise_signal(first)
            self.assertEqual(second, [])
            self.assertEqual(self.hashes.read_text(), BEFORE)

    def test_a_full_disk_does_not_stop_the_restore(self) -> None:
        """The file comes back without writing anything, and keeps its mode."""
        self.hashes.chmod(0o644)
        with self.assertRaises(ValueError), restored_on_error(self.hashes):
            self.hashes.write_text("new")
            full = mock.patch.object(Path, "write_text", side_effect=OSError("disk full"))
            full.start()
            self.addCleanup(full.stop)
            raise ValueError
        self.assertEqual(self.hashes.read_text(), BEFORE)
        self.assertEqual(self.hashes.stat().st_mode & 0o777, 0o644)
        self.assertEqual(list(self.hashes.parent.iterdir()), [self.hashes])

    def test_a_signal_never_leaves_the_backup(self) -> None:
        """Neither one while the copy is made nor one while it is removed."""
        for target, name in ((shutil, "copy"), (Path, "unlink")):
            original = getattr(target, name)

            def interrupted(*args: Any, original: Any = original, **kwargs: Any) -> Any:  # noqa: ANN401
                signal.raise_signal(signal.SIGHUP)
                return original(*args, **kwargs)

            with (
                self.subTest(name=name),
                self.assertRaises(SystemExit),
                mock.patch.object(target, name, interrupted),
                restored_on_error(self.hashes),
            ):
                pass
            self.assertEqual(self.hashes.read_text(), BEFORE)
            self.assertEqual(list(self.hashes.parent.iterdir()), [self.hashes])

    def test_a_failed_restore_keeps_the_backup(self) -> None:
        """The error says where the old contents are."""
        with (
            self.assertRaises(OSError) as raised,
            mock.patch("updater.hashes_file.os.replace", side_effect=OSError("I/O error")),
            restored_on_error(self.hashes),
        ):
            self.hashes.write_text("new")
            raise ValueError
        (backup,) = self.hashes.parent.glob(".hashes.json.orig")
        self.assertEqual(backup.read_text(), BEFORE)
        self.assertIn(str(backup), raised.exception.__notes__[0])

    def test_a_killed_updater_is_reported(self) -> None:
        """The next run stops instead of taking the unbuilt version for the current one."""
        script = (
            "import os, signal, sys; from pathlib import Path; from updater import *\n"
            "path = Path(sys.argv[1])\n"
            "with restored_on_error(path):\n"
            "    save_hashes(path, {'version': '2.0'})\n"
            "    os.kill(os.getpid(), signal.SIGKILL)\n"
        )
        environment = {**os.environ, "PYTHONPATH": os.pathsep.join(sys.path)}
        killed = subprocess.run(
            [sys.executable, "-c", script, self.hashes], env=environment, check=False
        )
        self.assertEqual(killed.returncode, -signal.SIGKILL)
        backup = self.hashes.with_name(".hashes.json.orig")
        self.assertEqual(backup.read_text(), BEFORE)
        with self.assertRaisesRegex(RuntimeError, "was killed or could not restore the file"):
            load_hashes(self.hashes)
        self.assertEqual(backup.read_text(), BEFORE)
        # Back at the old contents, by hand or with `git checkout`, nothing is left to do.
        self.hashes.write_text(BEFORE)
        self.assertEqual(load_hashes(self.hashes)["version"], "1.0")
        self.assertFalse(backup.exists())

    def test_a_deleted_backup_does_not_stop_the_restore(self) -> None:
        """`git clean -f` during the build removes the untracked backup."""
        with self.assertRaises(ValueError), restored_on_error(self.hashes):
            save_hashes(self.hashes, {"version": "2.0"})
            self.hashes.with_name(".hashes.json.orig").unlink()
            raise ValueError
        self.assertEqual(self.hashes.read_text(), BEFORE)

    def test_a_block_inside_another_restores_its_own_contents(self) -> None:
        """A dependency hash is calculated inside the block that also covers the build."""
        with self.assertRaises(KeyError), restored_on_error(self.hashes):
            save_hashes(self.hashes, {"version": "2.0"})
            with self.assertRaises(ValueError), restored_on_error(self.hashes):
                save_hashes(self.hashes, {"version": "3.0"})
                raise ValueError
            self.assertEqual(load_hashes(self.hashes), {"version": "2.0"})
            raise KeyError
        self.assertEqual(self.hashes.read_text(), BEFORE)
        self.assertEqual(list(self.hashes.parent.iterdir()), [self.hashes])

    def test_a_signal_waits_for_the_save(self) -> None:
        """Ctrl-C during a save leaves the complete new file."""
        write_text = Path.write_text

        def interrupted(path: Path, text: str) -> int:
            signal.raise_signal(signal.SIGINT)
            self.assertEqual(self.hashes.read_text(), BEFORE)
            return write_text(path, text)

        with (
            self.assertRaises(KeyboardInterrupt),
            mock.patch.object(Path, "write_text", interrupted),
        ):
            save_hashes(self.hashes, {"version": "2.0"})
        self.assertEqual(load_hashes(self.hashes), {"version": "2.0"})

    def test_an_ignored_signal_stays_ignored(self) -> None:
        """A run under nohup survives the hangup."""
        self.addCleanup(signal.signal, signal.SIGHUP, signal.signal(signal.SIGHUP, signal.SIG_IGN))
        with restored_on_error(self.hashes):
            signal.raise_signal(signal.SIGHUP)
            self.hashes.write_text("new")
        self.assertEqual(self.hashes.read_text(), "new")
        self.assertEqual(list(self.hashes.parent.iterdir()), [self.hashes])

    def test_a_second_updater_changes_nothing(self) -> None:
        """Its failure would undo the first one's update, and the reverse."""
        script = (
            "import sys; from pathlib import Path; from updater import *\n"
            "path = Path(sys.argv[1])\n"
            "if sys.argv[2] == 'load': load_hashes(path)\n"
            "if sys.argv[2] == 'save': save_hashes(path, {})\n"
            "with restored_on_error(path): path.write_text('second')\n"
        )
        command = [sys.executable, "-c", script, self.hashes]
        environment = {**os.environ, "PYTHONPATH": os.pathsep.join(sys.path)}
        with restored_on_error(self.hashes):
            for action in ("load", "save", "update"):
                with self.subTest(action=action):
                    second = subprocess.run(
                        [*command, action],
                        env=environment,
                        stderr=subprocess.PIPE,
                        text=True,
                        check=False,
                    )
                    self.assertEqual(second.returncode, 1)
                    self.assertIn("Another updater is changing", second.stderr)
                    if action == "load":
                        self.assertIn("in load_hashes", second.stderr)
                    self.assertEqual(self.hashes.read_text(), BEFORE)
            save_hashes(self.hashes, {"version": "2.0"})
        self.assertEqual(load_hashes(self.hashes), {"version": "2.0"})
        subprocess.run([*command, "update"], env=environment, check=True)
        self.assertEqual(self.hashes.read_text(), "second")


if __name__ == "__main__":
    unittest.main()
