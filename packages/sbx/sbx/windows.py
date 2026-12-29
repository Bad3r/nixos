# Copyright (c) 2026 Bad3r
"""Windows sandboxes, cloned from an exported golden copy and driven through qemu-ga.

Windows runs no SSH on vsock, so the guest agent carries every command and
file, and the domain gets no vsock device at all.
"""

import base64
import json
import re
import secrets
import shutil
import sys
import tarfile
import tempfile
import time
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from pathlib import Path, PurePosixPath, PureWindowsPath
from typing import IO, TYPE_CHECKING, Any, NoReturn, cast

from sbx import journal
from sbx.agent import (
    SETTLE,
    GuestExec,
    Stop,
    reply_data,
    reply_error,
    reply_int,
    reply_object,
    returned,
)
from sbx.errors import SbxError

if TYPE_CHECKING:
    from collections.abc import Callable, Iterable, Sequence

    from sbx.model import Backend, ExecResult

POWERSHELL = r"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"
TASKKILL = r"C:\Windows\System32\taskkill.exe"
# Where `run --in` copies land.
INBOX = "C:\\sbx\\"
STAGING = r"C:\Windows\Temp"
# Version directories are export times, so their names sort by age.
VERSION_PATTERN = re.compile(r"\d{8}T\d{6}Z")
DISK = "disk.qcow2"
NVRAM = "nvram.fd"
TPM = "tpm"
VARS = "VARS.fd"
FILE_CHUNK = 1 << 20
# Deeper trees could exhaust file descriptors when the host deletes them.
MAX_DEPTH = 128
# Bounds on the host memory that listing a guest archive takes.
MAX_ENTRIES = 1_000_000
MAX_NAMES = 512 << 20
# All extension headers in front of one member, since tarfile holds them at once.
MAX_EXTENSION = 1 << 20
_EXTENSIONS = (
    tarfile.XHDTYPE,
    tarfile.SOLARIS_XHDTYPE,
    tarfile.GNUTYPE_LONGNAME,
    tarfile.GNUTYPE_LONGLINK,
)
AGENT_TIMEOUT = 60
OPERATION_TIMEOUT = 600
HYPERV = (
    "relaxed",
    "vapic",
    "spinlocks",
    "vpindex",
    "runtime",
    "synic",
    "stimer",
    "frequencies",
    "tlbflush",
    "ipi",
)

PREAMBLE = "$ErrorActionPreference = 'Stop'\n$Data = [Console]::In.ReadToEnd() | ConvertFrom-Json\n"
TAR = '& "$env:SystemRoot\\System32\\tar.exe"'
EXTRACT = f"""
try {{
  New-Item -ItemType Directory -Force -Path $Data.destination | Out-Null
  {TAR} -x -f $Data.archive -C $Data.destination
  if ($LASTEXITCODE -ne 0) {{ throw "tar exited $LASTEXITCODE" }}
}} finally {{
  Remove-Item -LiteralPath $Data.archive -Force
}}
"""
PACK = f"""
Get-Item -LiteralPath (Join-Path $Data.parent $Data.leaf) -Force | Out-Null
{TAR} -c -f $Data.archive -C $Data.parent -- $Data.leaf
if ($LASTEXITCODE -ne 0) {{ throw "tar exited $LASTEXITCODE" }}
"""
REMOVE = """
if (Test-Path -LiteralPath $Data.path) { Remove-Item -LiteralPath $Data.path -Force }
"""


@dataclass(frozen=True)
class WindowsSettings:
    """Firmware, defaults, and export directories of the Windows bases."""

    firmware: str
    memory_mib: int
    bases: dict[str, Path]
    export_unit: str

    @classmethod
    def load(cls, raw: dict[str, Any]) -> WindowsSettings:
        """Read the `windows` object of the settings file."""
        bases = cast("dict[str, str]", raw["bases"])
        return cls(
            firmware=raw["firmware"],
            memory_mib=raw["memoryMiB"],
            bases={name: Path(directory) for name, directory in bases.items()},
            export_unit=raw["exportUnit"],
        )

    def unit(self, base: str) -> str:
        """Return the system unit that exports a base."""
        return f"{self.export_unit}@{base}.service"


def versions(directory: Path) -> list[Path]:
    """Return the exports of a base, oldest first; a partial export has a dot name."""
    if not directory.is_dir():
        return []
    return sorted(
        entry
        for entry in directory.iterdir()
        if VERSION_PATTERN.fullmatch(entry.name) and entry.is_dir() and not entry.is_symlink()
    )


def newest(settings: WindowsSettings, base: str) -> Path:
    """Return the newest export of a base."""
    found = versions(settings.bases[base])
    if not found:
        msg = (
            f"Windows base '{base}' has no export; after the golden copy of its guest exists, "
            f"run `systemctl start {settings.unit(base)}` as the owner"
        )
        raise SbxError(msg, code="base-missing")
    return found[-1]


def prepare(version: Path, directory: Path) -> None:
    """Give a new sandbox its own NVRAM and TPM state from an export."""
    (directory / "base").symlink_to(version)
    shutil.copyfile(version / NVRAM, directory / VARS)
    (directory / VARS).chmod(0o600)
    shutil.copytree(version / TPM, directory / TPM, copy_function=shutil.copyfile)
    (directory / TPM).chmod(0o700)
    for state in (directory / TPM).iterdir():
        state.chmod(0o600)


def adapt(domain: ET.Element, directory: Path, firmware: str) -> None:
    """Turn the sandbox template into a Windows guest of the golden copy's hardware."""
    domain.remove(_child(domain, "sysinfo"))
    devices = _child(domain, "devices")
    devices.remove(_child(devices, "vsock"))
    # A write past the file size limit fails with EFBIG; stopping keeps it from NTFS.
    _child(_child(devices, "disk"), "driver").set("error_policy", "stop")

    # The golden NVRAM holds enrolled keys, so the code is the firmware it came from.
    system = _child(domain, "os")
    system.clear()
    ET.SubElement(system, "type", arch="x86_64", machine="q35").text = "hvm"
    loader = ET.SubElement(
        system, "loader", {"readonly": "yes", "secure": "yes", "type": "pflash", "format": "raw"}
    )
    loader.text = firmware
    ET.SubElement(system, "nvram", format="raw").text = str(directory / VARS)
    ET.SubElement(system, "boot", dev="hd")

    features = _child(domain, "features")
    hyperv = ET.SubElement(features, "hyperv", mode="custom")
    for name in HYPERV:
        element = ET.SubElement(hyperv, name, state="on")
        if name == "spinlocks":
            element.set("retries", "8191")
    ET.SubElement(features, "smm", state="on")

    clock = _child(domain, "clock")
    clock.clear()
    clock.set("offset", "localtime")
    for name, attributes in (
        ("rtc", {"tickpolicy": "catchup"}),
        ("pit", {"tickpolicy": "delay"}),
        ("hpet", {"present": "no"}),
        ("hypervclock", {"present": "yes"}),
    ):
        ET.SubElement(clock, "timer", {"name": name, **attributes})

    tpm = ET.SubElement(devices, "tpm", model="tpm-crb")
    backend = ET.SubElement(tpm, "backend", type="emulator", version="2.0")
    ET.SubElement(backend, "source", type="dir", path=str(directory / TPM))


def _child(parent: ET.Element, tag: str) -> ET.Element:
    element = parent.find(tag)
    if element is None:
        msg = f"the sandbox template lacks <{tag}>"
        raise SbxError(msg, code="internal")
    return element


def guest_path(value: str) -> PureWindowsPath:
    """Parse an absolute guest path, one that names its drive."""
    path = PureWindowsPath(value)
    if not path.is_absolute():
        msg = f"'{value}' is not an absolute Windows path such as C:\\Users\\Public"
        raise SbxError(msg, code="invalid-argument")
    return path


class Guest:
    """The guest agent of one running Windows sandbox."""

    def __init__(
        self,
        backend: Backend,
        domain: str,
        *,
        clock: Callable[[], float] = time.monotonic,
        pause: Callable[[float], None] = time.sleep,
    ) -> None:
        """Bind to a domain; commands' deadlines run on `clock`."""
        self._backend = backend
        self._domain = domain
        self._exec = GuestExec(
            lambda execute, arguments: self.call(execute, **arguments), clock=clock, pause=pause
        )

    def call(self, execute: str, **arguments: object) -> object:
        """Run one agent command and return its `return` value."""
        command: dict[str, object] = {"execute": execute}
        if arguments:
            command["arguments"] = arguments
        return returned(self._backend.agent(self._domain, command, AGENT_TIMEOUT), execute)

    def execute(
        self,
        command: Sequence[str],
        *,
        timeout: float | None,
        limit: int,
        stdin: bytes | None = None,
    ) -> ExecResult:
        """Run a guest program with captured output; a timeout kills its process tree."""
        if not command:
            msg = "give the command after --"
            raise SbxError(msg, code="usage")
        stop = Stop(self._kill, SETTLE)
        return self._exec.run(
            command[0], command[1:], timeout=timeout, limit=limit, stdin=stdin, stops=(stop,)
        )

    def _kill(self, pid: int) -> str | None:
        # taskkill also fails for a process that exited on its own meanwhile.
        return self._exec.helper(TASKKILL, ["/PID", str(pid), "/T", "/F"])

    def powershell(self, script: str, data: dict[str, str]) -> None:
        """Run a PowerShell script with its input on stdin, never in an argument."""
        encoded = base64.b64encode((PREAMBLE + script).encode("utf-16-le")).decode()
        argv = [POWERSHELL, "-NoProfile", "-NonInteractive", "-EncodedCommand", encoded]
        result = self.execute(
            argv, timeout=OPERATION_TIMEOUT, limit=1 << 16, stdin=json.dumps(data).encode()
        )
        if result.status() != 0:
            detail = result.transport_error or result.stderr.decode(errors="replace").strip()
            msg = f"a guest operation exited {result.status()}: {detail}"
            raise SbxError(msg, code="guest-command")

    def _open(self, path: str, mode: str) -> int:
        return reply_int(self.call("guest-file-open", path=path, mode=mode), "handle")

    def upload(self, path: str) -> _Upload:
        """Open a guest file for writing."""
        return _Upload(self, self._open(path, "wb"))

    def _read(self, handle: int) -> tuple[bytes, bool]:
        reply = reply_object(
            self.call("guest-file-read", handle=handle, count=FILE_CHUNK), "guest-file-read"
        )
        data = reply_data(reply.get("buf-b64", ""), "buf-b64")
        eof = reply.get("eof") is True
        # Windows signals the end with an empty read, so an empty one without it repeats.
        if not data and not eof:
            msg = "guest-file-read returned no data before the end of the file"
            raise reply_error(msg)
        return data, eof

    def download(self, path: str, out: IO[bytes], budget: int) -> int:
        """Copy a guest file into `out`, failing once it passes `budget` bytes."""
        handle = self._open(path, "rb")
        total = 0
        try:
            while True:
                data, eof = self._read(handle)
                total += len(data)
                if total > budget:
                    _over_budget(budget)
                out.write(data)
                if eof:
                    break
        except BaseException:
            cleanup(lambda: self.call("guest-file-close", handle=handle), f"close {path}")
            raise
        self.call("guest-file-close", handle=handle)
        return total


class _Upload:
    """A buffered writer into one open guest file, for tarfile's stream mode."""

    def __init__(self, guest: Guest, handle: int) -> None:
        self._guest = guest
        self._handle = handle
        self._buffer = bytearray()
        self._failed = False
        self._closed = False

    def write(self, data: bytes) -> int:
        if self._failed:
            return len(data)
        self._buffer += data
        while len(self._buffer) >= FILE_CHUNK:
            chunk = bytes(self._buffer[:FILE_CHUNK])
            del self._buffer[:FILE_CHUNK]
            self._send(chunk)
        return len(data)

    def _fail(self) -> None:
        self._failed = True
        self._buffer.clear()

    def _send(self, data: bytes) -> None:
        try:
            reply = reply_object(
                self._guest.call(
                    "guest-file-write",
                    handle=self._handle,
                    **{"buf-b64": base64.b64encode(data).decode()},
                ),
                "guest-file-write",
            )
            count = reply_int(reply.get("count"), "count")
        except BaseException:
            self._fail()
            raise
        if count != len(data):
            self._fail()
            msg = "guest-file-write wrote less than it was sent"
            raise SbxError(msg, code="guest-command")

    def close(self) -> None:
        """Send the rest and close the guest file."""
        if self._closed:
            return
        self._closed = True
        try:
            if self._buffer and not self._failed:
                self._send(bytes(self._buffer))
                self._buffer.clear()
        except BaseException:
            cleanup(
                lambda: self._guest.call("guest-file-close", handle=self._handle),
                "close the guest archive",
            )
            raise
        self._guest.call("guest-file-close", handle=self._handle)

    def abort(self) -> None:
        """Discard buffered data and close the guest file without hiding the active error."""
        if self._closed:
            return
        self._closed = True
        self._fail()
        cleanup(
            lambda: self._guest.call("guest-file-close", handle=self._handle),
            "close the guest archive",
        )


def _staging() -> str:
    return f"{STAGING}\\sbx-{secrets.token_hex(4)}.tar"


def copy_in(guest: Guest, source: Path, destination: str) -> str:
    """Copy a host path into a guest directory, which is created if missing."""
    target = guest_path(destination)
    archive = _staging()
    upload = guest.upload(archive)
    try:
        try:
            # Links were checked against the copy roots, so dereferencing stays inside them.
            with tarfile.open(
                fileobj=cast("IO[bytes]", upload), mode="w|", dereference=True
            ) as tar:
                try:
                    tar.add(source, arcname=source.name)
                except BaseException:
                    # Abort before TarFile.__exit__ flushes _Stream.buf into upload.write().
                    upload.abort()
                    raise
        except BaseException:
            upload.abort()
            raise
        upload.close()
    except BaseException:
        cleanup(lambda: guest.powershell(REMOVE, {"path": archive}), f"remove {archive}")
        raise
    guest.powershell(EXTRACT, {"archive": archive, "destination": str(target)})
    return str(target)


class _Member(tarfile.TarInfo):
    """A member refused before tarfile reads more of its headers than fits in memory.

    tarfile calls these methods for every header; its public frombuf is never called.
    """

    def _proc_member(self, archive: tarfile.TarFile) -> tarfile.TarInfo:
        if self.type == tarfile.XGLTYPE:
            # tarfile copies its records into every later member, and Windows tar writes none.
            msg = "a global extension header"
            raise tarfile.ReadError(msg)
        if self.type == tarfile.GNUTYPE_SPARSE:
            _not_plain(self.name)
        # The archive's offset stays at a member's first extension header until its data is found.
        held = self.offset - archive.offset + self.size
        if self.type in _EXTENSIONS and not (self.size >= 0 and held <= MAX_EXTENSION):
            msg = f"extension headers of {held} bytes"
            raise tarfile.ReadError(msg)
        # typeshed does not list this method, which tarfile documents as the one to override.
        return cast("tarfile.TarInfo", super()._proc_member(archive))  # pyright: ignore[reportAttributeAccessIssue, reportUnknownMemberType]

    def _proc_gnusparse_10(
        self, member: tarfile.TarInfo, headers: dict[str, str], _archive: tarfile.TarFile
    ) -> NoReturn:
        # This format keeps a map of any length in the member's data.
        _not_plain(headers.get("GNU.sparse.name", member.name))


def copy_out(guest: Guest, source: PureWindowsPath, stage: Path, budget: int) -> None:
    """Copy a guest file or directory into `stage`, refusing links and special files."""
    archive = _staging()
    with tempfile.TemporaryFile(dir=stage) as local:
        try:
            guest.powershell(
                PACK, {"parent": str(source.parent), "leaf": source.name, "archive": archive}
            )
            size = guest.download(archive, local, budget)
        except BaseException:
            cleanup(lambda: guest.powershell(REMOVE, {"path": archive}), f"remove {archive}")
            raise
        guest.powershell(REMOVE, {"path": archive})
        local.seek(0)
        try:
            with tarfile.open(fileobj=local, mode="r:", tarinfo=_Member) as tar:
                # The archive stays on disk while it is extracted, so its size counts too.
                members = _check_members(tar, source.name, budget - size, stage.stat().st_blksize)
                # tarfile takes a damaged header after the first member for the archive's end.
                local.seek(tar.offset)
                if local.read(tarfile.BLOCKSIZE) != bytes(tarfile.BLOCKSIZE):
                    msg = "it is damaged or cut short"
                    raise tarfile.ReadError(msg)
                tar.extractall(stage, members=members, filter="data")
        except (
            tarfile.TarError,
            ValueError,
            OverflowError,
            IndexError,
            RecursionError,
            MemoryError,
        ) as error:
            msg = f"the guest archive is invalid: {error}"
            raise SbxError(msg, code="agent-reply") from error


def _too_many() -> NoReturn:
    msg = f"the guest archive holds more than {MAX_ENTRIES} entries"
    raise SbxError(msg, code="agent-reply")


def _not_plain(name: str) -> NoReturn:
    msg = f"{name!r} is not a plain file or directory"
    raise SbxError(msg, code="path-denied")


def _over_budget(budget: int) -> NoReturn:
    msg = f"the copy passed its {budget >> 20}M budget under the disk cap and floor"
    raise SbxError(msg, code="disk-full")


def cleanup(step: Callable[[], object], what: str) -> None:
    """Run a cleanup on an error path; its own failure is journaled, never raised over the error."""
    try:
        step()
    except SbxError as error:
        journal.record(f"cannot {what}: {error}", code="cleanup-failed")


def _new_parents(charged: dict[tuple[int, str], int], parts: tuple[str, ...]) -> int:
    """Add a path to charged; return how many of its parent directories were not in it.

    A path is kept as its parent's number and its last part, which stays small at any depth.
    """
    new = 0
    parent = 0
    for depth, part in enumerate(parts, 1):
        number = charged.get((parent, part))
        if number is None:
            number = charged[parent, part] = len(charged) + 1
            new += depth < len(parts)
        parent = number
    return new


def _check_members(
    archive: Iterable[tarfile.TarInfo], leaf: str, room: int, block: int
) -> list[tarfile.TarInfo]:
    """Check each member as it is read, so a refused archive is not listed any further."""
    members: list[tarfile.TarInfo] = []
    total = 0
    names = 0
    charged: dict[tuple[int, str], int] = {}
    for member in archive:
        parts = PurePosixPath(member.name).parts
        if member.name.startswith("/") or not parts or parts[0] != leaf or ".." in parts:
            msg = f"the guest archive holds {member.name!r} outside {leaf!r}"
            raise SbxError(msg, code="path-denied")
        if len(parts) > MAX_DEPTH:
            msg = f"the guest archive nests deeper than {MAX_DEPTH} levels"
            raise SbxError(msg, code="agent-reply")
        if not (member.isreg() or member.isdir()) or member.issparse():
            _not_plain(member.name)
        if member.size < 0:
            msg = f"the guest archive holds a negative size for {member.name!r}"
            raise SbxError(msg, code="agent-reply")
        # Allocation rounds up to whole blocks, and every entry costs at least one more.
        total += -(-member.size // block) * block + block
        # Extraction also creates parent directories the archive does not list.
        total += _new_parents(charged, parts) * block
        if total > room:
            _over_budget(room)
        # Extraction ignores these, and an extension header can make each one large.
        member.pax_headers = {}
        member.linkname = member.uname = member.gname = ""
        member.uid = member.gid = 0
        members.append(member)
        if max(len(members), len(charged)) > MAX_ENTRIES:
            _too_many()
        names += sys.getsizeof(member.name)
        if names > MAX_NAMES:
            msg = f"the names in the guest archive take more than {MAX_NAMES >> 20}M"
            raise SbxError(msg, code="agent-reply")
    if not members:
        msg = f"the guest archive holds no {leaf!r}"
        raise SbxError(msg, code="agent-reply")
    return members
