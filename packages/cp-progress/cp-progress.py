# Copyright (c) 2026 Bad3r
"""Run cp, with one progress line for the whole job once it takes over a second.

cp does all the copying with the arguments it was given. This program only
watches it: /proc says how much it has read, and its -v lines, which are not
shown, say how many files it has started.
"""

from __future__ import annotations

import contextlib
import getopt
import os
import resource
import selectors
import shutil
import signal
import stat
import subprocess
import sys
import threading
import time
from collections import deque
from pathlib import Path
from typing import NoReturn

SHOW_AFTER_SECONDS = 1.0
REDRAW_SECONDS = 0.25
RATE_WINDOW_SECONDS = 10.0
# cp also reads configuration files of its own. Below this it has copied no
# data, because the filesystem shares the blocks or the files are empty.
MIN_COPIED_BYTES = 1024 * 1024

# The device and inode of a file, and a folder with those of its parents.
type Identity = tuple[int, int]
type Folder = tuple[str, frozenset[Identity]]

SHORT_OPTIONS = "abdfiHlLnprst:uvxPRS:TZ"
LONG_OPTIONS = [
    "archive",
    "attributes-only",
    "backup=?",
    "context=?",
    "copy-contents",
    "debug",
    "dereference",
    "force",
    "help",
    "interactive",
    "keep-directory-symlink",
    "link",
    "no-clobber",
    "no-dereference",
    "no-preserve=",
    "no-target-directory",
    "one-file-system",
    "parents",
    "preserve=?",
    "recursive",
    "reflink=?",
    "remove-destination",
    "sparse=",
    "strip-trailing-slashes",
    "suffix=",
    "symbolic-link",
    "target-directory=",
    "update=?",
    "verbose",
    "version",
]
# Prompts and per-file lines don't mix with a progress line.
PLAIN_OPTIONS = {"-i", "--interactive", "-v", "--verbose", "--debug", "--help", "--version"}
# With these, how much cp will read isn't known beforehand.
UNKNOWN_TOTAL_OPTIONS = {
    "-n",
    "--no-clobber",
    "-u",
    "--update",
    "-x",
    "--one-file-system",
    "--sparse",
}


def run_plain_cp(args: list[str]) -> NoReturn:
    """Replace this process with cp."""
    # Python ignores SIGPIPE, and an ignored signal stays ignored across exec.
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)
    os.execvp("cp", ["cp", *args])  # noqa: S606


def is_character_device(path: str) -> bool:
    """Tell whether the path leads to a terminal or a similar device."""
    try:
        return stat.S_ISCHR(os.stat(path).st_mode)  # noqa: PTH116
    except OSError:
        return False


def destination_device(target: str) -> int | None:
    """Return the device id where cp writes target, or None if unknown."""
    if not target:
        return None
    path = Path(target)
    while True:
        try:
            return os.stat(path).st_dev  # noqa: PTH116
        except FileNotFoundError:
            parent = path.parent
            if parent == path:
                return None
            path = parent
        except OSError:
            return None


class Sources:
    """What the operands add up to, counted while cp already runs."""

    def __init__(self, options: list[tuple[str, str]], operands: list[str]) -> None:
        """Work out what cp will copy from its parsed arguments."""
        names = {name for name, _ in options}
        has_target_directory = not names.isdisjoint({"-t", "--target-directory"})
        self.paths = operands if has_target_directory else operands[:-1]
        self.recursive = not names.isdisjoint({"-a", "--archive", "-r", "-R", "--recursive"})
        self.follow_operands = self.follow_nested = not self.recursive
        self.preserve_links = False
        self._may_clone = True
        for name, value in options:
            if name in {"-a", "--archive", "-d"}:
                self.preserve_links = True
            elif name in {"--preserve", "--no-preserve"} and not {"links", "all"}.isdisjoint(
                value.split(",")
            ):
                self.preserve_links = name == "--preserve"
            if name in {"-L", "--dereference"}:
                self.follow_operands = self.follow_nested = True
            elif name == "-H":
                self.follow_operands, self.follow_nested = True, False
            elif name in {"-a", "--archive", "-d", "-P", "--no-dereference"}:
                self.follow_operands = self.follow_nested = False
            if name == "--reflink":
                # GNU cp accepts unambiguous prefixes; bare --reflink means always.
                self._may_clone = not value or not "never".startswith(value)
        self.bytes = 0
        self.files = 0
        self.counted = False
        self.mixed_devices = False
        self._devices: set[int] = set()
        self._hard_links: set[Identity] = set()
        self._countable = names.isdisjoint(UNKNOWN_TOTAL_OPTIONS)
        self._target = self._destination(options, operands)
        self.merges = self.recursive and self._merges(options)

    @staticmethod
    def _destination(options: list[tuple[str, str]], operands: list[str]) -> str:
        """Return the destination operand or the -t directory."""
        target = operands[-1] if operands else ""
        for name, value in options:
            if name in {"-t", "--target-directory"}:
                target = value
        return target

    def _merges(self, options: list[tuple[str, str]]) -> bool:
        """Tell whether a source folder already exists in the destination."""
        nested = all(
            name not in {"-T", "--no-target-directory", "--parents"} for name, _ in options
        )
        if not nested:
            return Path(self._target).is_dir()
        return any(
            Path(self._target, os.path.basename(path.rstrip("/"))).is_dir()  # noqa: PTH119
            for path in self.paths
        )

    def start_counting(self) -> None:
        """Count in the background, unless the options leave the total open."""
        if self._countable:
            threading.Thread(target=self._count, daemon=True).start()

    def _count(self) -> None:
        pending: list[Folder] = []
        for path in self.paths:
            self._add(path, frozenset(), pending, follow=self.follow_operands)
        while pending:
            folder, parents = pending.pop()
            # cp reports what it can't read.
            with contextlib.suppress(OSError), os.scandir(folder) as entries:
                for entry in entries:
                    self._add(entry.path, parents, pending, follow=self.follow_nested)
        dest_dev = destination_device(self._target) if self._may_clone else None
        self.mixed_devices = (
            dest_dev is not None and dest_dev in self._devices and len(self._devices) > 1
        )
        self.counted = True

    def _add(
        self, path: str, parents: frozenset[Identity], pending: list[Folder], *, follow: bool
    ) -> None:
        try:
            info = os.stat(path, follow_symlinks=follow)  # noqa: PTH116
        except OSError:
            return
        identity = (info.st_dev, info.st_ino)
        if stat.S_ISDIR(info.st_mode):
            # Like cp, don't follow a link back into a parent folder.
            if not self.recursive or identity in parents:
                return
            pending.append((path, parents | {identity} if self.follow_nested else parents))
        elif self.preserve_links and (info.st_nlink > 1 or follow):
            # With links preserved, cp copies a file once and hard-links repeats
            # when it has multiple links or was reached by following links.
            if identity in self._hard_links:
                self.files += 1
                return
            self._hard_links.add(identity)
        self.files += 1
        if stat.S_ISREG(info.st_mode):
            # cp skips the holes of a sparse file.
            size = min(info.st_size, info.st_blocks * 512)
            self.bytes += size
            if self._may_clone and size:
                self._devices.add(info.st_dev)


def inherited_descriptors() -> frozenset[str]:
    """List the file descriptors that the shell opened."""
    inherited: set[str] = set()
    for fd in os.listdir("/proc/self/fd"):  # noqa: PTH208
        # The one that lists the folder is closed by now.
        with contextlib.suppress(OSError):
            if os.get_inheritable(int(fd)):
                inherited.add(fd)
    return frozenset(inherited)


class CopiedBytes:
    """How much file data a process has copied."""

    def __init__(self, pid: int, inherited: frozenset[str] = frozenset()) -> None:
        """Open the counters of a process that has just started."""
        self.pid = pid
        self._inherited = inherited
        self._io: int | None = None
        # Once the process exits, only root could still open this file. A quick
        # copy can be over by now, and then there is nothing to show.
        with contextlib.suppress(OSError):
            self._io = os.open(f"/proc/{pid}/io", os.O_RDONLY)

    def read(self) -> int:
        """Return the bytes copied so far; works until the process is waited for."""
        if self._io is None:
            return 0
        counted = self._counted(self._io)
        for _ in range(3):
            unfinished = self._unfinished()
            before, counted = counted, self._counted(self._io)
            # Otherwise a call finished in between and may be in both numbers.
            if counted == before:
                return counted + unfinished
        return counted

    @staticmethod
    def _counted(io: int) -> int:
        return int(os.pread(io, 64, 0).split()[1])

    def _unfinished(self) -> int:
        # One copy_file_range call covers up to 2 GiB and counts only once it
        # returns. Until then the output file is longer than its offset.
        source_sizes: set[int] = set()
        outputs: list[tuple[int, int]] = []
        # The file can be closed at any moment.
        with contextlib.suppress(OSError):
            for fd in os.listdir(f"/proc/{self.pid}/fd"):  # noqa: PTH208
                if fd in self._inherited:
                    continue
                with open(f"/proc/{self.pid}/fdinfo/{fd}", encoding="ascii") as fdinfo:  # noqa: PTH123
                    position = int(fdinfo.readline().split()[1])
                    flags = int(fdinfo.readline().split()[1], 8)
                info = os.stat(f"/proc/{self.pid}/fd/{fd}")  # noqa: PTH116
                if not stat.S_ISREG(info.st_mode):
                    continue
                if flags & os.O_ACCMODE == os.O_RDONLY:
                    source_sizes.add(info.st_size)
                else:
                    outputs.append((info.st_size, position))
        # A clone is complete at once, with its offset still at the start.
        return sum(
            max(0, size - position)
            for size, position in outputs
            if position or size not in source_sizes
        )


def format_size(size: float) -> str:
    """Format a byte count, such as 3.4 GiB."""
    for unit in ("B", "KiB", "MiB", "GiB"):
        if size < 1024:  # noqa: PLR2004
            return f"{size:.0f} {unit}" if unit == "B" else f"{size:.1f} {unit}"
        size /= 1024
    return f"{size:.1f} TiB"


def format_time(seconds: float) -> str:
    """Format a duration, such as 0:42 or 1:02:03."""
    minutes, second = divmod(int(seconds), 60)
    hour, minute = divmod(minutes, 60)
    return f"{hour}:{minute:02}:{second:02}" if hour else f"{minute}:{second:02}"


class ProgressLine:
    """The line on the terminal, drawn over itself."""

    def __init__(self, sources: Sources, copied_bytes: CopiedBytes) -> None:
        """Start measuring now."""
        self.sources = sources
        self._copied_bytes = copied_bytes
        self.started = time.monotonic()
        self.copied = 0
        self.files_started = 0
        self.shown = False
        self.visible = False
        self.at_line_start = True
        self._partial_line = b""
        self._samples: deque[tuple[float, int]] = deque([(self.started, 0)])

    @staticmethod
    def _in_foreground() -> bool:
        try:
            return os.tcgetpgrp(2) == os.getpgrp()
        except OSError:
            return False

    @staticmethod
    def _write(text: str) -> None:
        # The terminal can be gone; that must not end the copy.
        with contextlib.suppress(OSError):
            os.write(2, text.encode())

    def _describe(self) -> str:
        sources = self.sources
        if self.copied < MIN_COPIED_BYTES:
            # The last file named may still be in progress.
            done = max(0, self.files_started - 1)
            # cp doesn't name a folder that already exists, so the total would be too high.
            if not sources.counted or not sources.files or sources.merges:
                return f"{done} files"
            done = min(done, sources.files)
            percent = min(99, done * 100 // sources.files)
            return f"{percent:3}%  {done} of {sources.files} files"

        then, before = self._samples[0]
        now, _ = self._samples[-1]
        rate = max(0, self.copied - before) / (now - then) if now > then else 0.0
        speed = f"{format_size(rate)}/s"
        # Cloned files on the destination device never appear in copied bytes.
        if not sources.counted or not sources.bytes or sources.mixed_devices:
            return f"{format_size(self.copied)}  {speed}"
        copied = min(self.copied, sources.bytes)
        percent = min(99, copied * 100 // sources.bytes)
        text = f"{percent:3}%  {format_size(copied)} of {format_size(sources.bytes)}  {speed}"
        if rate > 0:
            text += f"  {format_time((sources.bytes - copied) / rate)} left"
        return text

    def count_files(self, output: bytes) -> None:
        """Count the files named in cp's -v output."""
        *lines, self._partial_line = (self._partial_line + output).split(b"\n")
        # Other lines say that cp removed an existing file first.
        self.files_started += sum(b" -> " in line for line in lines)

    def measure(self) -> None:
        """Take the number of bytes copied so far."""
        self.copied = self._copied_bytes.read()

    def update(self) -> None:
        """Measure, and draw once the job has run long enough."""
        now = time.monotonic()
        self.measure()
        self._samples.append((now, self.copied))
        while now - self._samples[0][0] > RATE_WINDOW_SECONDS:
            self._samples.popleft()
        if now - self.started < SHOW_AFTER_SECONDS or not self.at_line_start:
            return
        if not self._in_foreground():
            self.visible = False
            return
        width = shutil.get_terminal_size().columns
        self._write(f"\r\x1b[K{f'cp {self._describe()}'[: width - 1]}")
        self.shown = self.visible = True

    def clear(self) -> None:
        """Remove the line."""
        if self.visible and self._in_foreground():
            self._write("\r\x1b[K")
        self.visible = False

    def pass_on(self, message: bytes) -> None:
        """Print what cp wrote to stderr above the line."""
        self.clear()
        self.at_line_start = message.endswith(b"\n")
        with contextlib.suppress(OSError):
            os.write(2, message)

    def finish(self, *, succeeded: bool) -> None:
        """Replace the line with a summary, if there was one."""
        self.clear()
        if succeeded and self.shown and self._in_foreground():
            if self.copied < MIN_COPIED_BYTES:
                amount = f"{self.files_started} files"
            else:
                amount = format_size(self.copied)
            self._write(f"cp: {amount} in {format_time(time.monotonic() - self.started)}\n")


def watch(cp: subprocess.Popen[bytes], line: ProgressLine) -> None:
    """Follow cp until it closes both its outputs."""
    assert cp.stdout is not None  # noqa: S101
    assert cp.stderr is not None  # noqa: S101
    with selectors.DefaultSelector() as selector:
        selector.register(cp.stdout, selectors.EVENT_READ)
        selector.register(cp.stderr, selectors.EVENT_READ)
        next_update = time.monotonic() + REDRAW_SECONDS
        while selector.get_map():
            for key, _ in selector.select(max(0.0, next_update - time.monotonic())):
                data = os.read(key.fd, 65536)
                if not data:
                    selector.unregister(key.fileobj)
                elif key.fileobj is cp.stdout:
                    line.count_files(data)
                else:
                    line.pass_on(data)
            if time.monotonic() >= next_update:
                line.update()
                next_update = time.monotonic() + REDRAW_SECONDS


def send(cp: subprocess.Popen[bytes], number: int) -> None:
    """Signal cp without reaping it, which Popen.send_signal() can do."""
    # The counters are gone once cp is reaped.
    if cp.returncode is None:
        with contextlib.suppress(ProcessLookupError):
            os.kill(cp.pid, number)


def die_from(signal_number: int) -> NoReturn:
    """End the way cp ended, so the shell sees an interrupt as one."""
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    # The handling of SIGKILL can't be set, and is always the default.
    with contextlib.suppress(OSError):
        signal.signal(signal_number, signal.SIG_DFL)
    os.kill(os.getpid(), signal_number)
    sys.exit(128 + signal_number)


def main() -> int:
    """Run cp and return its exit status."""
    args = sys.argv[1:]
    if not (os.isatty(1) and os.isatty(2)) or os.environ.get("TERM") == "dumb":
        run_plain_cp(args)
    try:
        options, operands = getopt.gnu_getopt(args, SHORT_OPTIONS, LONG_OPTIONS)
    except getopt.GetoptError:
        # cp explains what is wrong.
        run_plain_cp(args)
    # cp's own stdout is a pipe below, so /dev/stdout would lead to that.
    if any(name in PLAIN_OPTIONS for name, _ in options) or (
        operands and is_character_device(operands[-1])
    ):
        run_plain_cp(args)

    # Ctrl+C reaches cp by itself; a signal sent to this process alone doesn't.
    received: list[int] = []
    running: list[subprocess.Popen[bytes]] = []

    def forward(number: int, _frame: object) -> None:
        received.append(number)
        for process in running:
            send(process, number)

    for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT):
        # An ignored signal stays ignored, for cp too.
        if signal.getsignal(number) != signal.SIG_IGN:
            signal.signal(number, forward)
    sources = Sources(options, operands)
    inherited = inherited_descriptors()
    # An operand such as <(command) names an open file descriptor.
    with subprocess.Popen(
        ["cp", "-v", *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE, close_fds=False
    ) as cp:
        running.append(cp)
        # One can arrive before cp exists.
        for number in received:
            send(cp, number)
        sources.start_counting()
        line = ProgressLine(sources, CopiedBytes(cp.pid, inherited))
        watch(cp, line)
        # What cp read since the last update stays readable until it is waited for.
        line.measure()
        status = cp.wait()
    line.finish(succeeded=status == 0)
    if status < 0:
        die_from(-status)
    return status


if __name__ == "__main__":
    sys.exit(main())
