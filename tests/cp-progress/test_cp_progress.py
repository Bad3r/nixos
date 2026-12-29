# Copyright (c) 2026 Bad3r
"""cp-progress copies what cp copies, and shows one line for the whole job.

A copy is slow here because one of its sources is a FIFO: cp waits on it until
the test writes to it.
"""

from __future__ import annotations

import importlib.machinery
import importlib.util
import os
import pty
import re
import select
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from typing import TYPE_CHECKING
from unittest import mock

if TYPE_CHECKING:
    import types

SUBJECT = shutil.which("cp-progress") or sys.exit("cp-progress is not on PATH")
LOADER = importlib.machinery.SourceFileLoader("cp_progress", SUBJECT)
MIB = 1024 * 1024
TIMEOUT = 20.0


def load_subject() -> types.ModuleType:
    """Import the packaged cp-progress script as a module."""
    spec = importlib.util.spec_from_loader(LOADER.name, LOADER)
    assert spec is not None  # noqa: S101
    module = importlib.util.module_from_spec(spec)
    LOADER.exec_module(module)
    return module


class Terminal:
    """A command running in a pseudo-terminal of its own."""

    def __init__(self, command: list[str], cwd: Path) -> None:
        """Start the command."""
        self.output = ""
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            try:
                os.chdir(cwd)
                os.environ.update(TERM="xterm", LC_ALL="C")
                os.execvp(command[0], command)  # noqa: S606
            finally:
                # A child that stays here would run the remaining tests as well.
                os._exit(127)

    def read(self, pattern: str | None = None) -> str:
        """Read until the pattern shows up, or to the end."""
        deadline = time.monotonic() + TIMEOUT
        while pattern is None or not re.search(pattern, self.output):
            if not select.select([self.fd], [], [], max(0, deadline - time.monotonic()))[0]:
                message = f"timed out waiting for {pattern!r} in {self.output!r}"
                raise AssertionError(message)
            try:
                data = os.read(self.fd, 65536)
            except OSError:
                data = b""
            if not data:
                if pattern is None:
                    break
                message = f"ended without {pattern!r}: {self.output!r}"
                raise AssertionError(message)
            self.output += data.decode()
        return self.output

    def type(self, text: str) -> None:
        """Send keys."""
        os.write(self.fd, text.encode())

    def finish(self) -> int:
        """Read the rest and return the exit status, negative for a signal."""
        self.read()
        # Closing first can hang up on a command that is still exiting.
        status = os.waitpid(self.pid, 0)[1]
        os.close(self.fd)
        return os.waitstatus_to_exitcode(status)


def snapshot(root: Path) -> dict[str, tuple[object, ...]]:
    """Describe every path below root, except for times cp sets to now."""
    result: dict[str, tuple[object, ...]] = {}
    inodes: dict[int, str] = {}
    for path in sorted(root.rglob("*")):
        info = path.lstat()
        name = str(path.relative_to(root))
        content: object = None
        if path.is_symlink():
            content = path.readlink()
        elif path.is_file():
            # Without the zeros of the sparse file, which make a failure unreadable.
            content = (info.st_size, path.read_bytes().rstrip(b"\0"))
        same_as = inodes.setdefault(info.st_ino, name)
        result[name] = (oct(info.st_mode), content, same_as)
    return result


def comparable_output(arguments: list[str], output: str) -> list[str]:
    """Split the output into lines, sorted if cp walks a folder.

    The order of a folder's entries can differ between two identical folders.
    """
    lines = output.splitlines(keepends=True)
    return lines if {"tree", "tree/", "loop"}.isdisjoint(arguments) else sorted(lines)


class CpProgressTest(unittest.TestCase):
    """The packaged command against the real cp."""

    def setUp(self) -> None:
        """Create an empty folder."""
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)

    def fixture(self, name: str) -> Path:
        """Create a folder with one of everything cp treats specially."""
        root = self.root / name
        for folder in ("a", "b", "dir", "tree/sub"):
            (root / folder).mkdir(parents=True)
        for file, content in {
            "a/f": "from a",
            "b/f": "from b",
            "new": "new",
            "target": "old",
            "tree/one": "1",
            "tree/sub/two": "2",
            "10:30.log": "log",
            "with\nnewline": "x",
            "dir/new": "existing",
        }.items():
            (root / file).write_text(content)
        (root / "link").symlink_to("target")
        (root / "loop").mkdir()
        (root / "loop/one").symlink_to(".")
        (root / "loop/two").symlink_to("../loop")
        (root / "tree/dangling").symlink_to("nowhere")
        (root / "tree/hard").hardlink_to(root / "tree/one")
        os.utime(root / "new", (1, 1))
        with (root / "sparse").open("wb") as file:
            file.truncate(MIB)
        return root

    def test_same_as_cp(self) -> None:
        """Files, exit status and messages match the real cp's."""
        for arguments in (
            ["-a", "new", "link"],
            ["-a", "a/f", "b/f", "dir/"],
            ["-a", "tree", "dir"],
            ["-a", "tree/", "dir/"],
            ["-a", "tree", "copy"],
            ["-r", "tree", "copy"],
            ["-aL", "link", "copy"],
            ["-aT", "tree", "dir"],
            ["-at", "dir", "new", "link"],
            ["-a", "--target-dir=dir", "tree"],
            ["-a", "10:30.log", "with\nnewline", "dir"],
            ["-a", "--backup=numbered", "new", "target"],
            ["-ab", "-S", ".old", "new", "target"],
            ["-an", "new", "dir"],
            ["-au", "new", "dir"],
            ["-a", "--update=none-fail", "new", "dir"],
            ["-al", "tree", "copy"],
            ["-as", "new", "copy"],
            ["-aL", "loop", "copy"],
            ["-a", "--parents", "tree/sub/two", "dir"],
            ["-a", "--remove-destination", "new", "link"],
            ["-a", "sparse", "copy"],
            ["-av", "tree", "copy"],
            ["new", "copy"],
            ["new", "/dev/stdout"],
            ["new", "/dev/null"],
            ["tree", "copy"],
            ["-a", "missing", "new", "dir"],
            ["-a", "new", "target", "missing"],
            ["-a", "new", "new"],
            ["-a", "new"],
            ["-a", "--", "new", "-odd"],
            ["-a", "--unknown", "new", "copy"],
            ["-a", "--sparse=wrong", "new", "copy"],
            [],
        ):
            with self.subTest(arguments=arguments):
                results: list[tuple[object, ...]] = []
                for command in ("cp", SUBJECT):
                    root = self.fixture("work")
                    terminal = Terminal([command, *arguments], root)
                    status = terminal.finish()
                    output = comparable_output(arguments, terminal.output)
                    results.append((status, output, snapshot(root)))
                    shutil.rmtree(root)
                self.assertEqual(results[0], results[1])

    def test_process_substitution(self) -> None:
        """A source can be a file descriptor the shell opened."""
        root = self.fixture("work")
        script = f'"{SUBJECT}" <(echo generated) copy'
        self.assertEqual(Terminal(["bash", "-c", script], root).finish(), 0)
        self.assertEqual((root / "copy").read_text(), "generated\n")

    def test_prompt(self) -> None:
        """-i asks and obeys the answer."""
        for answer, content in (("n", "old"), ("y", "new")):
            root = self.fixture(answer)
            terminal = Terminal([SUBJECT, "-ai", "new", "target"], root)
            terminal.read(r"overwrite 'target'\?")
            terminal.type(f"{answer}\n")
            terminal.finish()
            self.assertEqual((root / "target").read_text(), content)

    def test_without_a_terminal(self) -> None:
        """A pipe gets the output of cp alone, also from a slow copy."""
        root = self.slow_job([b"x" * MIB])
        with subprocess.Popen(
            [SUBJECT, "0", "fifo", "dir"],
            cwd=root,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        ) as process:
            time.sleep(1.5)
            (root / "fifo").write_text("")
            output = process.communicate()[0]
        self.assertEqual((process.returncode, output), (0, b""))

    def slow_job(self, contents: list[bytes]) -> Path:
        """Create numbered source files, a FIFO and a target folder."""
        for number, content in enumerate(contents):
            (self.root / str(number)).write_bytes(content)
        os.mkfifo(self.root / "fifo")
        (self.root / "dir").mkdir()
        return self.root

    def test_progress_of_the_whole_job(self) -> None:
        """The percentage covers all files, and a summary stays behind."""
        root = self.slow_job([b"x" * MIB] * 4)
        terminal = Terminal([SUBJECT, "0", "1", "2", "fifo", "3", "dir"], root)
        terminal.read(r"cp  75%  3\.0 MiB of 4\.0 MiB  ")
        (root / "fifo").write_text("")
        self.assertEqual(terminal.finish(), 0)
        self.assertRegex(terminal.output, r"\r\x1b\[Kcp: 4\.0 MiB in 0:0\d\r\n$")
        self.assertEqual(terminal.output.count("\n"), 1)

    def test_progress_without_data(self) -> None:
        """Files that need no data copied are counted instead."""
        root = self.slow_job([b""] * 4)
        # cp writes its -v lines in blocks, so make them long enough to fill one.
        padding = "./" * 1900
        sources = [f"{padding}{number}" for number in range(3)]
        terminal = Terminal([SUBJECT, *sources, "fifo", "3", "dir"], root)
        terminal.read(r"cp  \d\d%  [12] of 5 files")
        (root / "fifo").write_text("")
        self.assertEqual(terminal.finish(), 0)
        self.assertRegex(terminal.output, r"cp: 5 files in 0:0\d\r\n$")

    def test_replaced_files_count_once(self) -> None:
        """The lines about removed files aren't counted."""
        root = self.slow_job([b""] * 3)
        for number in range(3):
            (root / "dir" / str(number)).write_text("old")
        command = [SUBJECT, "--remove-destination", "0", "1", "2", "fifo", "dir"]
        terminal = Terminal(command, root)
        terminal.read("of 4 files")
        (root / "fifo").write_text("")
        self.assertEqual(terminal.finish(), 0)
        self.assertRegex(terminal.output, r"cp: 4 files in 0:0\d\r\n$")

    def test_links_to_parent_folders(self) -> None:
        """Counting with -L ends, and counts each folder once."""
        root = self.slow_job([b"x" * MIB])
        (root / "loop").mkdir()
        (root / "0").rename(root / "loop/0")
        for name in ("one", "two", "three"):
            (root / "loop" / name).symlink_to(".")
        terminal = Terminal([SUBJECT, "-rL", "--copy-contents", "loop", "fifo", "dir"], root)
        terminal.read(r"cp  99%  1\.0 MiB of 1\.0 MiB")
        (root / "fifo").write_text("")
        self.assertEqual(terminal.finish(), 1)

    def test_clone_is_not_copied_data(self) -> None:
        """A complete output with its offset at 0 is a clone, a partial one isn't."""
        module = load_subject()
        (self.root / "source").write_bytes(b"x" * 4 * MIB)
        measured: list[int] = []
        with (
            (self.root / "source").open("rb") as source,
            (self.root / "copy").open("wb") as output,
            subprocess.Popen(["sleep", "60"], stdin=source, stdout=output) as process,
        ):
            copied = module.CopiedBytes(process.pid)
            # Its own start-up reads must be over.
            before = -1
            while before != (before := copied.read()):
                time.sleep(0.2)
            for size in (4 * MIB, 3 * MIB):
                output.truncate(size)
                measured.append(round(copied.read() / MIB))
            process.kill()
        self.assertEqual(measured, [0, 3])

    def test_no_percentage_when_unknown(self) -> None:
        """With -u the files cp will skip aren't known, so no total is shown."""
        root = self.slow_job([b"x" * MIB])
        terminal = Terminal([SUBJECT, "-u", "0", "fifo", "dir"], root)
        terminal.read(r"cp 1\.0 MiB  \S+ \S+/s")
        (root / "fifo").write_text("")
        self.assertEqual(terminal.finish(), 0)
        self.assertNotIn("%", terminal.output)

    def test_error_during_progress(self) -> None:
        """An error gets a line of its own, and the status is cp's."""
        root = self.slow_job([b"x" * MIB])
        terminal = Terminal([SUBJECT, "0", "fifo", "missing", "dir"], root)
        terminal.read(r"cp  99%")
        (root / "fifo").write_text("")
        self.assertEqual(terminal.finish(), 1)
        self.assertRegex(terminal.output, r"\r\x1b\[Kcp: cannot stat 'missing': [^\r\n]+\r\n$")

    def test_hard_links(self) -> None:
        """Hard links count once only if cp preserves them."""
        root = self.slow_job([b"x" * MIB])
        (root / "1").hardlink_to(root / "0")
        for options, total in (("-d", "1"), ("-p", "2")):
            command = [SUBJECT, options, "--copy-contents", "0", "1", "fifo", "dir"]
            if options == "-d":
                command.insert(2, "-L")
            terminal = Terminal(command, root)
            terminal.read(rf"cp  99%  {total}\.0 MiB of {total}\.0 MiB")
            (root / "fifo").write_text("")
            self.assertEqual(terminal.finish(), 0)

    def test_followed_links_counted_once(self) -> None:
        """Symlinks to one file count once only when cp preserves links."""
        root = self.slow_job([b"x" * MIB])
        (root / "l1").symlink_to(root / "0")
        (root / "l2").symlink_to(root / "0")
        for index, (options, total) in enumerate(
            (
                (["-aL"], "1"),
                (["-aH"], "1"),
                (["-rL"], "2"),
                (["-aL", "--no-preserve=links"], "2"),
            )
        ):
            with self.subTest(options=options):
                target = root / f"dir{index}"
                target.mkdir()
                command = [SUBJECT, *options, "--reflink=never", "--copy-contents"]
                command += ["l1", "l2", "fifo", str(target)]
                terminal = Terminal(command, root)
                terminal.read(rf"cp  99%  {total}\.0 MiB of {total}\.0 MiB")
                (root / "fifo").write_text("")
                self.assertEqual(terminal.finish(), 0)

        # Check combinations that differ in whether links are followed.
        module = load_subject()
        real_dir = root / "real"
        real_dir.mkdir()
        (real_dir / "f").write_bytes(b"x" * MIB)
        (root / "l3").symlink_to(real_dir / "f")
        (root / "l4").symlink_to(real_dir / "f")
        (root / "tree").mkdir()
        (root / "tree/sub").mkdir()
        (root / "tree/sub/g").write_bytes(b"x" * MIB)
        (root / "tree/sdir").symlink_to("sub")
        for options, sources, expected_mib, expected_files in (
            ([("-L", ""), ("--preserve", "links")], [str(root / "l3"), str(root / "l4")], 1, 2),
            ([("--preserve", "links")], [str(root / "l3"), str(root / "l4")], 1, 2),
            ([("-a", ""), ("-H", "")], [str(real_dir), str(root / "l3")], 2, 3),
            ([("-a", ""), ("-L", "")], [str(root / "tree")], 1, 5),
        ):
            with self.subTest(sources_options=options):
                counted = module.Sources(options, [*sources, str(root / "dir")])
                counted._count()  # noqa: SLF001
                self.assertEqual(round(counted.bytes / MIB), expected_mib)
                self.assertEqual(counted.files, expected_files)

    def test_mixed_clone_and_copy_devices(self) -> None:
        """Byte progress omits percentage when sources mix destination and other devices."""
        module = load_subject()
        a = str(self.root / "dev1_a")
        b = str(self.root / "dev1_b")
        empty = str(self.root / "dev1_empty")
        c = str(self.root / "dev2_a")
        dst = str(self.root / "dst")
        new_dst = str(self.root / "dst/new")
        other = str(self.root / "other_dst")
        entries = {
            a: (1, 10, 4 * MIB, stat.S_IFREG | 0o644),
            b: (1, 11, 4 * MIB, stat.S_IFREG | 0o644),
            empty: (1, 12, 0, stat.S_IFREG | 0o644),
            c: (2, 20, 4 * MIB, stat.S_IFREG | 0o644),
            dst: (1, 30, 0, stat.S_IFDIR | 0o755),
            other: (3, 40, 0, stat.S_IFDIR | 0o755),
        }

        def fake_stat(path: os.PathLike[str] | str, **_kwargs: object) -> SimpleNamespace:
            text = os.fspath(path)
            if text not in entries:
                raise FileNotFoundError(text)
            dev, ino, size, mode = entries[text]
            return SimpleNamespace(
                st_mode=mode,
                st_ino=ino,
                st_dev=dev,
                st_nlink=1,
                st_size=size,
                st_blocks=size // 512,
            )

        def describe(options: list[tuple[str, str]], operands: list[str]) -> str:
            with mock.patch.object(module.os, "stat", side_effect=fake_stat):
                sources = module.Sources(options, operands)
                sources._count()  # noqa: SLF001
            line = module.ProgressLine(sources, module.CopiedBytes(-1))
            line.copied = 4 * MIB
            line._samples.append((line.started + 1.0, 4 * MIB))  # noqa: SLF001
            return line._describe()  # noqa: SLF001

        for label, options, operands, expect_percent in (
            ("mixed_default", [], [a, c, dst], False),
            ("mixed_reflink_never", [("--reflink", "never")], [a, c, dst], True),
            ("mixed_reflink_n", [("--reflink", "n")], [a, c, dst], True),
            ("mixed_reflink_neve", [("--reflink", "neve")], [a, c, dst], True),
            ("mixed_reflink_auto_prefix", [("--reflink", "au")], [a, c, dst], False),
            (
                "mixed_reflink_last_wins",
                [("--reflink", "never"), ("--reflink", "auto")],
                [a, c, dst],
                False,
            ),
            (
                "mixed_reflink_prefix_last_wins",
                [("--reflink", "n"), ("--reflink", "au")],
                [a, c, dst],
                False,
            ),
            ("mixed_reflink_bare", [("--reflink", "")], [a, c, dst], False),
            ("mixed_other_dst", [], [a, c, other], True),
            ("single_device", [], [a, b, dst], True),
            ("mixed_new_dst", [], [a, c, new_dst], False),
            ("mixed_target_dir_opt", [("-t", dst)], [a, c], False),
            ("empty_on_dst_dev", [], [empty, c, dst], True),
        ):
            with self.subTest(case=label):
                text = describe(options, operands)
                self.assertEqual("%" in text, expect_percent, f"{label}: {text!r}")
                self.assertEqual("left" in text, expect_percent, f"{label}: {text!r}")

    def test_killed(self) -> None:
        """A cp killed outright ends the wrapper the same way."""
        root = self.slow_job([b"x" * MIB])
        terminal = Terminal([SUBJECT, "0", "fifo", "dir"], root)
        terminal.read("MiB of")
        child = Path(f"/proc/{terminal.pid}/task/{terminal.pid}/children").read_text()
        os.kill(int(child), signal.SIGKILL)
        self.assertEqual(terminal.finish(), -signal.SIGKILL)

    def test_ignored_signal(self) -> None:
        """A signal the shell ignores doesn't stop the copy."""
        root = self.slow_job([b"x" * MIB])
        script = f'trap "" HUP; exec "{SUBJECT}" 0 fifo dir'
        terminal = Terminal(["bash", "-c", script], root)
        terminal.read("MiB of")
        os.kill(terminal.pid, signal.SIGHUP)
        time.sleep(0.5)
        (root / "fifo").write_text("")
        self.assertEqual(terminal.finish(), 0)

    def test_closed_output(self) -> None:
        """Without a stderr or stdout the file is still copied."""
        root = self.fixture("work")
        for closed in ("1", "2"):
            script = f'"{SUBJECT}" new copy{closed} {closed}>&-'
            self.assertEqual(Terminal(["bash", "-c", script], root).finish(), 0)
            self.assertEqual((root / f"copy{closed}").read_text(), "new")

    def test_existing_folder(self) -> None:
        """Files copied into an existing copy get no percentage, as cp skips its folders."""
        root = self.slow_job([])
        (root / "tree/sub").mkdir(parents=True)
        (root / "tree/file").touch()
        (root / "dir/tree").mkdir()
        terminal = Terminal([SUBJECT, "-r", "--copy-contents", "tree", "fifo", "dir"], root)
        terminal.read(r"cp \d files")
        (root / "fifo").write_text("")
        self.assertEqual(terminal.finish(), 0)
        self.assertNotIn("%", terminal.output)

    def test_open_log_of_the_shell(self) -> None:
        """A file the shell has open for writing isn't copied data."""
        root = self.slow_job([b"x" * MIB] * 2)
        (root / "log").write_bytes(b"x" * 3 * MIB)
        script = f'exec 3>>log; exec "{SUBJECT}" 0 fifo 1 dir'
        terminal = Terminal(["bash", "-c", script], root)
        terminal.read(r"cp  50%  1\.0 MiB of 2\.0 MiB")
        (root / "fifo").write_text("")
        self.assertEqual(terminal.finish(), 0)

    def test_interrupt(self) -> None:
        """Ctrl+C and a signal to cp-progress alone both stop cp."""
        root = self.slow_job([b"x" * MIB])
        for number in (signal.SIGINT, signal.SIGTERM):
            terminal = Terminal([SUBJECT, "0", "fifo", "dir"], root)
            terminal.read("MiB of")
            children = Path(f"/proc/{terminal.pid}/task/{terminal.pid}/children").read_text()
            if number == signal.SIGINT:
                terminal.type("\x03")
            else:
                os.kill(terminal.pid, number)
            self.assertEqual(terminal.finish(), -number)
            self.assertRegex(terminal.output, r"\r\x1b\[K$")
            self.assertFalse(Path(f"/proc/{children.strip()}").exists())


if __name__ == "__main__":
    unittest.main()
