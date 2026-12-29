# Copyright (c) 2026 Bad3r
"""Windows sandboxes against a fake guest agent that emulates the guest's tar and PowerShell."""

import base64
import dataclasses
import io
import json
import tarfile
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path, PureWindowsPath
from typing import IO, TYPE_CHECKING, Any, cast
from unittest import mock

from sbx import model, pipeline, windows
from sbx.errors import SbxError
from sbx.model import ExecOptions
from sbx.results import GcAction, SandboxView
from sbx.sandboxes import Sandboxes
from sbx.windows import WindowsSettings

from . import test_core
from .test_core import NOW, FakeBackend

if TYPE_CHECKING:
    from sbx.config import Settings

FIRMWARE = "/nix/store/ovmf/FV/OVMF_CODE.fd"
VERSIONS = ("20261001T000000Z", "20261002T000000Z")


def _b64(data: bytes) -> str:
    return base64.b64encode(data).decode()


def raw_header(name: str, kind: bytes, size: int = 0, mtime: bytes | None = None) -> bytes:
    """Return a GNU tar header block that tarfile would not write itself."""
    header = bytearray(512)
    encoded = name.encode("ascii")
    header[: len(encoded)] = encoded
    header[100:108] = b"0000644\x00"
    header[108:116] = b"0000000\x00"
    header[116:124] = b"0000000\x00"
    header[124:136] = f"{size:011o}\x00".encode("ascii")
    header[136:148] = b"00000000000\x00" if mtime is None else mtime
    header[156:157] = kind
    header[257:265] = b"ustar  \x00"
    header[148:156] = b"        "
    header[148:156] = f"{sum(header):06o}\x00 ".encode("ascii")
    return bytes(header)


class FakeWindows(FakeBackend):
    """A guest agent whose C: drive is a host directory."""

    def __init__(self, drive: Path) -> None:
        """Start with an empty drive and no processes."""
        super().__init__()
        self.drive = drive
        self.processes: dict[int, dict[str, Any] | None] = {}
        self.handles: dict[int, IO[bytes]] = {}
        self.commands: list[list[str]] = []
        self.started: dict[int, list[str]] = {}
        self.hang: set[str] = set()
        self.kill_exit = 0
        self.link_in_pack = False
        self.stall_reads = False
        self.exit_on_kill = False
        self.short_writes = False
        self.fail_remove = False
        self.counter = 100

    def host(self, path: str) -> Path:
        """Map a guest path on C: to the drive directory."""
        parsed = PureWindowsPath(path)
        if parsed.drive != "C:":
            raise AssertionError(path)
        return self.drive.joinpath(*parsed.parts[1:])

    def agent(self, domain: str, command: dict[str, object], timeout: int) -> dict[str, Any]:  # noqa: ARG002
        """Answer the agent commands sbx sends to Windows."""
        execute = command["execute"]
        arguments = cast("dict[str, Any]", command.get("arguments", {}))
        self.counter += 1
        match execute:
            case "guest-ping":
                value: object = {}
            case "guest-exec":
                argv = [arguments["path"], *arguments["arg"]]
                self.commands.append(argv)
                self.started[self.counter] = argv
                stdin = base64.b64decode(arguments.get("input-data", ""))
                running = argv[0] in self.hang
                self.processes[self.counter] = None if running else self.program(argv, stdin)
                value = {"pid": self.counter}
            case "guest-exec-status":
                status = self.processes[arguments["pid"]]
                value = {"exited": False} if status is None else {"exited": True, **status}
            case "guest-file-open":
                target = self.host(arguments["path"])
                self.handles[self.counter] = target.open(arguments["mode"])
                value = self.counter
            case "guest-file-write":
                data = base64.b64decode(arguments["buf-b64"])
                written = self.handles[arguments["handle"]].write(data)
                value = {"count": written - int(self.short_writes), "eof": False}
            case "guest-file-read":
                handle = self.handles[arguments["handle"]]
                data = b"" if self.stall_reads else handle.read(arguments["count"])
                eof = not data and not self.stall_reads
                value = {"count": len(data), "buf-b64": _b64(data), "eof": eof}
            case "guest-file-close":
                self.handles.pop(arguments["handle"]).close()
                value = {}
            case _:
                raise AssertionError(execute)
        return {"return": value}

    def program(self, argv: list[str], stdin: bytes) -> dict[str, Any]:
        """Emulate the guest programs sbx runs; anything else echoes its arguments."""
        if argv[0] == windows.TASKKILL:
            if self.exit_on_kill or self.kill_exit == 0:
                for pid, status in self.processes.items():
                    if status is None:
                        self.processes[pid] = {"exitcode": 1}
            return {"exitcode": self.kill_exit, "err-data": _b64(b"not found")}
        if argv[0] != windows.POWERSHELL:
            return {"exitcode": 3, "out-data": _b64(" ".join(argv[1:]).encode())}
        return self.powershell(base64.b64decode(argv[-1]).decode("utf-16-le"), json.loads(stdin))

    def powershell(self, script: str, data: dict[str, str]) -> dict[str, Any]:
        """Emulate the PowerShell operations sbx runs through the guest's tar.exe."""
        if windows.EXTRACT in script:
            destination = self.host(data["destination"])
            destination.mkdir(parents=True, exist_ok=True)
            archive = self.host(data["archive"])
            with tarfile.open(archive) as tar:
                tar.extractall(destination, filter="data")
            archive.unlink()
        elif windows.PACK in script:
            parent = self.host(data["parent"])
            with tarfile.open(self.host(data["archive"]), "w") as tar:
                tar.add(parent / data["leaf"], arcname=data["leaf"])
                if self.link_in_pack:
                    link = tarfile.TarInfo(f"{data['leaf']}/link")
                    link.type = tarfile.SYMTYPE
                    link.linkname = "/etc/passwd"
                    tar.addfile(link)
        elif windows.REMOVE in script:
            if self.fail_remove:
                return {"exitcode": 1, "err-data": _b64(b"access denied")}
            self.host(data["path"]).unlink(missing_ok=True)
        else:
            raise AssertionError(script)
        return {"exitcode": 0}


class WindowsTest(unittest.TestCase):
    """Rendering, ceilings, commands, copies, and export pruning of Windows sandboxes."""

    def setUp(self) -> None:
        """Reuse the core fixture, then add two exports of a Windows base."""
        # A module reference, so discovery does not collect the core suite a second time.
        fixture = test_core.SandboxesTest("test_parsers")
        fixture.setUp()
        self.addCleanup(fixture.doCleanups)
        self.scratch = fixture.scratch
        self.paths = fixture.paths
        self.base_dir = self.paths.bases / "win11"
        for version in VERSIONS:
            directory = self.base_dir / version
            (directory / windows.TPM).mkdir(parents=True)
            for name in (windows.DISK, windows.NVRAM, f"{windows.TPM}/tpm2-00.permall"):
                (directory / name).write_bytes(name.encode())
                (directory / name).chmod(0o400)
        (self.base_dir / ".partial-20261003T000000Z").mkdir()
        self.settings: Settings = dataclasses.replace(
            fixture.settings,
            windows=WindowsSettings(FIRMWARE, 4096, {"win11": self.base_dir}, "sbx-base"),
            file_bytes=12 << 30,
        )
        drive = self.scratch / "drive"
        (drive / "Windows" / "Temp").mkdir(parents=True)
        self.backend = FakeWindows(drive)

    def sandboxes(self) -> Sandboxes:
        """Bind the fake guest at a fixed clock."""
        return Sandboxes(
            self.settings, self.paths, lambda _slice: self.backend, "claude:one", lambda: NOW
        )

    def create(self, name: str = "w") -> SandboxView:
        """Create a Windows sandbox with default flags."""
        sandboxes = self.sandboxes()
        request = sandboxes.request(
            "win11", name=name, net="none", memory=None, cpus=None, ttl=None
        )
        return sandboxes.create(request)

    def test_domain(self) -> None:
        """The domain boots the export's firmware with its own NVRAM and TPM, without vsock."""
        self.create()
        directory = self.paths.sandbox("w")
        root = ET.fromstring(self.backend.xml["sbx-w"])  # noqa: S314
        loader = root.find("os/loader")
        self.assertIsNotNone(loader)
        self.assertEqual(loader.text, FIRMWARE)  # pyright: ignore[reportOptionalMemberAccess]
        self.assertEqual(loader.get("secure"), "yes")  # pyright: ignore[reportOptionalMemberAccess]
        self.assertEqual(root.findtext("os/nvram"), str(directory / windows.VARS))
        self.assertIsNone(root.find("os").get("firmware"))  # pyright: ignore[reportOptionalMemberAccess]
        self.assertEqual(root.find("features/smm").get("state"), "on")  # pyright: ignore[reportOptionalMemberAccess]
        self.assertIsNotNone(root.find("features/hyperv/synic"))
        self.assertEqual(root.find("clock").get("offset"), "localtime")  # pyright: ignore[reportOptionalMemberAccess]
        source = root.find("devices/tpm/backend/source")
        self.assertEqual(source.get("path"), str(directory / windows.TPM))  # pyright: ignore[reportOptionalMemberAccess]
        self.assertEqual(root.find("devices/disk/driver").get("error_policy"), "stop")  # pyright: ignore[reportOptionalMemberAccess]
        for absent in ("sysinfo", "devices/vsock", "devices/interface", "devices/graphics"):
            self.assertIsNone(root.find(absent), absent)
        self.assertEqual(root.findtext("memory"), "4096")
        newest = self.base_dir / VERSIONS[-1]
        self.assertEqual((directory / "base").readlink(), newest)
        self.assertEqual((directory / windows.VARS).read_bytes(), windows.NVRAM.encode())
        self.assertEqual((directory / windows.VARS).stat().st_mode & 0o777, 0o600)
        self.assertEqual(
            (directory / windows.TPM / "tpm2-00.permall").stat().st_mode & 0o777, 0o600
        )
        self.assertFalse((directory / "id_ed25519").exists())
        self.assertEqual(self.sandboxes().info("w").image, str(newest / windows.DISK))

    def test_refusals(self) -> None:
        """No export, `base build`, and a network are refused with the export unit named."""
        sandboxes = self.sandboxes()
        with self.assertRaises(SbxError) as refused:
            sandboxes.base_build("win11")
        self.assertEqual(refused.exception.code, "base-export")
        self.assertIn("sbx-base@win11.service", str(refused.exception))
        with self.assertRaises(SbxError) as refused:
            sandboxes.request("win11", name="w", net="egress", memory=None, cpus=None, ttl=None)
        self.assertIn("without a network", str(refused.exception))
        for version in VERSIONS:
            for path in sorted((self.base_dir / version).rglob("*"), reverse=True):
                path.unlink() if path.is_file() else path.rmdir()
            (self.base_dir / version).rmdir()
        with self.assertRaises(SbxError) as refused:
            self.create()
        self.assertEqual(refused.exception.code, "base-missing")
        self.assertIn("systemctl start sbx-base@win11.service", str(refused.exception))
        self.assertFalse(self.paths.sandbox("w").exists())

    def test_disk_reservation(self) -> None:
        """A Windows sandbox reserves the file size limit, not its larger virtual disk."""
        self.settings = dataclasses.replace(self.settings, disk_cap_bytes=30 << 30)
        self.create("w1")
        self.create("w2")
        with self.assertRaises(SbxError) as refused:
            self.create("w3")
        self.assertEqual(refused.exception.code, "disk-full")
        # Two Windows overlays and one 8G Linux overlay pass the 30G cap too.
        with self.assertRaises(SbxError) as refused:
            self.sandboxes().create(model.Request("nixos", "l1", "none", 2048, 2, 3600))
        self.assertEqual(refused.exception.code, "disk-full")

    def test_exec(self) -> None:
        """Commands run as given through guest-exec, with --json exit codes and no SSH."""
        self.create()
        argv = ("exec", "w", "--json", "--", "cmd.exe", "/c", "ver")
        result, code = test_core.dispatch(self.sandboxes(), *argv)
        self.assertEqual(code, 3)
        self.assertEqual(cast("dict[str, object]", result)["stdout"], "/c ver")
        self.assertEqual(self.backend.commands[-1], ["cmd.exe", "/c", "ver"])
        with self.assertRaises(SbxError) as refused:
            self.sandboxes().exec_attached("w", ["cmd.exe"], ExecOptions())
        self.assertEqual(refused.exception.code, "agent-only")
        for options in (
            ExecOptions(cwd="C:/"),
            ExecOptions(user="admin"),
            ExecOptions(env=("A=1",)),
        ):
            with self.subTest(options=options), self.assertRaises(SbxError) as refused:
                self.sandboxes().exec_capture("w", ["cmd.exe"], options)
            self.assertEqual(refused.exception.code, "unsupported")
        result = self.sandboxes().exec_capture("w", ["echo.exe"], ExecOptions(stdin=b"in"))
        self.assertEqual(result.exit_code, 3)

    def test_run_inputs_ignore_case(self) -> None:
        """Two inputs whose names differ only in case collide in the Windows inbox, not on Linux."""
        tmp = self.scratch / "tmp"
        inputs: list[str] = []
        for directory, leaf in (("a", "Report.txt"), ("b", "report.txt")):
            (tmp / directory).mkdir()
            (tmp / directory / leaf).write_text(leaf)
            inputs.append(str(tmp / directory / leaf))
        sandboxes = self.sandboxes()

        def plan(base: str) -> pipeline.RunPlan:
            request = sandboxes.request(
                base, name="r", net="none", memory=None, cpus=None, ttl=None
            )
            return sandboxes.plan_run(request, inputs, [], None)

        with self.assertRaises(SbxError) as refused:
            plan("win11")
        self.assertEqual(refused.exception.code, "invalid-argument")
        self.assertEqual(len(plan("nixos").inputs), 2)

    def test_timeout_kills_the_process_tree(self) -> None:
        """A timeout runs taskkill on the process tree and reports a failed kill."""
        self.create()
        self.backend.hang.add("slow.exe")
        now = [0.0]

        def pause(seconds: float) -> None:
            now[0] += seconds

        def run() -> model.ExecResult:
            sandboxes = self.sandboxes()
            sandboxes.monotonic = lambda: now[0]
            sandboxes.pause = pause
            return sandboxes.exec_capture("w", ["slow.exe"], ExecOptions(timeout=1))

        result = run()
        self.assertEqual((result.timed_out, result.killed, result.exit_code), (True, True, 1))
        self.assertEqual(result.stderr, b"")
        self.assertEqual(result.status(), 124)
        hung = next(pid for pid, argv in self.backend.started.items() if argv == ["slow.exe"])
        self.assertEqual(self.backend.commands[-1][:3], [windows.TASKKILL, "/PID", str(hung)])
        self.backend.kill_exit = 128
        result = run()
        self.assertFalse(result.killed)
        self.assertIn(b"may still run: not found", result.stderr)
        # A process that exits while taskkill fails is no failed kill.
        self.backend.exit_on_kill = True
        result = run()
        self.assertEqual((result.killed, result.stderr), (True, b""))

    def test_copies(self) -> None:
        """Copies in land under the guest directory; copies out arrive in xfer."""
        self.create()
        sandboxes = self.sandboxes()
        tree = self.scratch / "tmp" / "work"
        (tree / "sub").mkdir(parents=True)
        (tree / "sub" / "file").write_text("x")
        result = sandboxes.copy(str(tree), r"w:C:\Users\Public\in")
        self.assertEqual(result.target, r"w:C:\Users\Public\in")
        landed = self.backend.drive / "Users" / "Public" / "in" / "work" / "sub" / "file"
        self.assertEqual(landed.read_text(), "x")
        self.assertEqual(list((self.backend.drive / "Windows" / "Temp").iterdir()), [])
        with self.assertRaises(SbxError):
            sandboxes.copy(str(tree), "w:relative")

        report = self.backend.drive / "out" / "report"
        (report / "logs").mkdir(parents=True)
        (report / "logs" / "a.txt").write_text("a")
        result = sandboxes.copy(r"w:C:\out\report", None)
        copied = Path(str(result.target))
        self.assertEqual(copied, self.paths.sandbox("w") / "xfer" / "report")
        self.assertEqual((copied / "logs" / "a.txt").read_text(), "a")
        self.assertEqual(list((self.backend.drive / "Windows" / "Temp").iterdir()), [])
        for guest in ("C:\\", r"C:\out\.."):
            with self.subTest(guest=guest), self.assertRaises(SbxError):
                sandboxes.copy(f"w:{guest}", None)

    def test_copy_out_refusals(self) -> None:
        """A link, endless empty reads, or a copy past the budget leave nothing behind."""
        self.create()
        (self.backend.drive / "out" / "dir").mkdir(parents=True)
        (self.backend.drive / "out" / "dir" / "big").write_bytes(b"x" * (3 << 20))
        self.backend.stall_reads = True
        with self.assertRaises(SbxError) as refused:
            self.sandboxes().copy(r"w:C:\out\dir", None)
        self.assertEqual(refused.exception.code, "agent-reply")
        self.backend.stall_reads = False
        self.backend.link_in_pack = True
        with self.assertRaises(SbxError) as refused:
            self.sandboxes().copy(r"w:C:\out\dir", None)
        self.assertEqual(refused.exception.code, "path-denied")
        self.backend.link_in_pack = False
        self.settings = dataclasses.replace(self.settings, disk_cap_bytes=2 << 20)
        with self.assertRaises(SbxError) as refused:
            self.sandboxes().copy(r"w:C:\out\dir", None)
        self.assertEqual(refused.exception.code, "disk-full")
        self.assertEqual(list((self.paths.sandbox("w") / "xfer").iterdir()), [])
        self.assertEqual(list((self.backend.drive / "Windows" / "Temp").iterdir()), [])

    def test_copy_out_charges_blocks(self) -> None:
        """Many small files are charged whole blocks, so they cannot slip past the budget."""
        self.create()
        many = self.backend.drive / "out" / "many"
        many.mkdir(parents=True)
        for index in range(2000):
            (many / str(index)).write_bytes(b"x")
        self.settings = dataclasses.replace(self.settings, disk_cap_bytes=4 << 20)
        with self.assertRaises(SbxError) as refused:
            self.sandboxes().copy(r"w:C:\out\many", None)
        self.assertEqual(refused.exception.code, "disk-full")
        self.assertEqual(list((self.paths.sandbox("w") / "xfer").iterdir()), [])

    def test_cleanup_keeps_the_original_error(self) -> None:
        """A cleanup that fails after a failed transfer leaves the transfer's error standing."""
        self.create()
        tree = self.scratch / "tmp" / "work"
        tree.mkdir(parents=True)
        (tree / "file").write_text("x")
        self.backend.short_writes = True
        self.backend.fail_remove = True
        with self.assertRaises(SbxError) as refused:
            self.sandboxes().copy(str(tree), r"w:C:\Users\Public\in")
        self.assertIn("wrote less", str(refused.exception))

    def test_copy_out_rejects_traversal_and_invalid_tar(self) -> None:
        """Traversal members, corrupt archives, and empty tars raise SbxError cleanly."""
        self.create()
        (self.backend.drive / "out" / "dir").mkdir(parents=True)
        real_powershell = self.backend.powershell

        def pack_with(member_name: str | None, *, raw: bytes | None = None) -> Any:  # noqa: ANN401
            def powershell(script: str, data: dict[str, str]) -> dict[str, Any]:
                if windows.PACK not in script:
                    return real_powershell(script, data)
                archive = self.backend.host(data["archive"])
                if raw is not None:
                    archive.write_bytes(raw)
                else:
                    with tarfile.open(archive, "w") as tar:
                        if member_name is not None:
                            info = tarfile.TarInfo(member_name)
                            info.size = 1
                            tar.addfile(info, io.BytesIO(b"x"))
                return {"exitcode": 0}

            return powershell

        for name in ("dir/../evil", "dir/../../escape"):
            with (
                self.subTest(member=name),
                mock.patch.object(self.backend, "powershell", side_effect=pack_with(name)),
            ):
                with self.assertRaises(SbxError) as refused:
                    self.sandboxes().copy(r"w:C:\out\dir", None)
                self.assertEqual(refused.exception.code, "path-denied")
                self.assertEqual(list((self.paths.sandbox("w") / "xfer").iterdir()), [])
        for label, member, raw in (
            ("empty", None, None),
            ("corrupt", None, b"not a tar archive"),
        ):
            with (
                self.subTest(case=label),
                mock.patch.object(
                    self.backend, "powershell", side_effect=pack_with(member, raw=raw)
                ),
            ):
                with self.assertRaises(SbxError) as refused:
                    self.sandboxes().copy(r"w:C:\out\dir", None)
                self.assertEqual(refused.exception.code, "agent-reply")
                self.assertEqual(list((self.paths.sandbox("w") / "xfer").iterdir()), [])

    def test_copy_in_abort_does_not_flush_or_mask_error(self) -> None:
        """A failed >1 MiB upload sends no extra writes and keeps its error if close fails."""
        self.create()
        tree = self.scratch / "tmp" / "big"
        tree.mkdir(parents=True)
        (tree / "data.bin").write_bytes(b"x" * (windows.FILE_CHUNK + 128))
        self.backend.short_writes = True
        writes = 0
        real_agent = self.backend.agent

        def agent(domain: str, command: dict[str, object], timeout: int) -> dict[str, Any]:
            nonlocal writes
            if command["execute"] == "guest-file-write":
                writes += 1
            if command["execute"] == "guest-file-close":
                real_agent(domain, command, timeout)
                msg = "close failed"
                raise SbxError(msg, code="libvirt")
            return real_agent(domain, command, timeout)

        with (
            mock.patch.object(self.backend, "agent", side_effect=agent),
            self.assertRaises(SbxError) as refused,
        ):
            self.sandboxes().copy(str(tree), r"w:C:\Users\Public\in")
        self.assertIn("wrote less", str(refused.exception))
        self.assertEqual(writes, 1)

        self.backend.short_writes = False
        writes = 0
        with (
            mock.patch.object(self.backend, "agent", side_effect=agent),
            mock.patch.object(tarfile.TarFile, "add", side_effect=OSError("disk error")),
            self.assertRaises(OSError) as host_error,
        ):
            self.sandboxes().copy(str(tree), r"w:C:\Users\Public\in")
        self.assertEqual(str(host_error.exception), "disk error")
        self.assertEqual(writes, 0)

    def test_copy_in_abort_skips_stream_flush_near_chunk(self) -> None:
        """An error mid-directory with ~1 MiB buffered sends no write and keeps the error."""
        self.create()
        tree = self.scratch / "tmp" / "near"
        tree.mkdir(parents=True)
        # Keep buffered tar bytes just under FILE_CHUNK so _Stream.close() pushes them over.
        (tree / "a.bin").write_bytes(b"x" * (windows.FILE_CHUNK - 1024))
        (tree / "b.bin").write_bytes(b"y")
        writes = 0
        real_agent = self.backend.agent
        real_addfile = tarfile.TarFile.addfile

        def agent(domain: str, command: dict[str, object], timeout: int) -> dict[str, Any]:
            nonlocal writes
            if command["execute"] == "guest-file-write":
                writes += 1
                msg = "write failed during abort"
                raise SbxError(msg, code="libvirt")
            return real_agent(domain, command, timeout)

        def fail_second(
            tar: tarfile.TarFile, tarinfo: tarfile.TarInfo, fileobj: IO[bytes] | None = None
        ) -> None:
            if tarinfo.name.endswith("/b.bin"):
                msg = "disk error on second file"
                raise OSError(msg)
            real_addfile(tar, tarinfo, fileobj)

        with (
            mock.patch.object(self.backend, "agent", side_effect=agent),
            mock.patch.object(tarfile.TarFile, "addfile", autospec=True, side_effect=fail_second),
            self.assertRaises(OSError) as host_error,
        ):
            self.sandboxes().copy(str(tree), r"w:C:\Users\Public\in")
        self.assertEqual(str(host_error.exception), "disk error on second file")
        self.assertEqual(writes, 0)

    def test_copy_out_rejects_malformed_pax_archive(self) -> None:
        """PAX headers that make tarfile or extraction raise ValueError yield agent-reply."""
        self.create()
        (self.backend.drive / "out" / "dir").mkdir(parents=True)
        real_powershell = self.backend.powershell

        def pax_bytes(headers: dict[str, str]) -> bytes:
            buffer = io.BytesIO()
            with tarfile.open(fileobj=buffer, mode="w", format=tarfile.PAX_FORMAT) as tar:
                info = tarfile.TarInfo("dir/file")
                info.size = 1
                info.pax_headers = headers
                tar.addfile(info, io.BytesIO(b"x"))
            return buffer.getvalue()

        cases = (
            ("bad-sparse-realsize", {"GNU.sparse.realsize": "abc"}),
            (
                "bad-sparse-map",
                {"GNU.sparse.major": "0", "GNU.sparse.minor": "1", "GNU.sparse.map": "abc"},
            ),
            ("embedded-nul-path", {"path": "dir/good\x00evil"}),
        )
        for label, headers in cases:
            raw = pax_bytes(headers)

            def powershell(
                script: str, data: dict[str, str], *, payload: bytes = raw
            ) -> dict[str, Any]:
                if windows.PACK not in script:
                    return real_powershell(script, data)
                self.backend.host(data["archive"]).write_bytes(payload)
                return {"exitcode": 0}

            with (
                self.subTest(case=label),
                mock.patch.object(self.backend, "powershell", side_effect=powershell),
            ):
                with self.assertRaises(SbxError) as refused:
                    self.sandboxes().copy(r"w:C:\out\dir", None)
                self.assertEqual(refused.exception.code, "agent-reply")
                self.assertEqual(list((self.paths.sandbox("w") / "xfer").iterdir()), [])

    def test_copy_out_rejects_negative_member_size(self) -> None:
        """A negative PAX size cannot offset another member's budget charge."""
        self.create()
        (self.backend.drive / "out" / "dir").mkdir(parents=True)
        real_powershell = self.backend.powershell
        buffer = io.BytesIO()
        with tarfile.open(fileobj=buffer, mode="w", format=tarfile.PAX_FORMAT) as tar:
            fake = tarfile.TarInfo("dir/neg")
            fake.size = 1
            fake.pax_headers = {"GNU.sparse.realsize": str(-(10 << 20))}
            tar.addfile(fake, io.BytesIO(b"x"))
            big = tarfile.TarInfo("dir/big")
            big.size = 5 << 20
            tar.addfile(big, io.BytesIO(b"x" * (5 << 20)))
        raw = buffer.getvalue()

        def powershell(script: str, data: dict[str, str]) -> dict[str, Any]:
            if windows.PACK not in script:
                return real_powershell(script, data)
            self.backend.host(data["archive"]).write_bytes(raw)
            return {"exitcode": 0}

        self.settings = dataclasses.replace(self.settings, disk_cap_bytes=6 << 20)
        with (
            mock.patch.object(self.backend, "powershell", side_effect=powershell),
            self.assertRaises(SbxError) as refused,
        ):
            self.sandboxes().copy(r"w:C:\out\dir", None)
        self.assertEqual(refused.exception.code, "agent-reply")
        self.assertEqual(list((self.paths.sandbox("w") / "xfer").iterdir()), [])

    def test_copy_out_rejects_archive_exceptions(self) -> None:
        """Out-of-range times, damaged headers, and deep archives yield agent-reply."""
        self.create()
        (self.backend.drive / "out" / "dir").mkdir(parents=True)
        real_powershell = self.backend.powershell

        def pax_bytes(headers: dict[str, str]) -> bytes:
            buffer = io.BytesIO()
            with tarfile.open(fileobj=buffer, mode="w", format=tarfile.PAX_FORMAT) as tar:
                info = tarfile.TarInfo("dir/file")
                info.size = 1
                info.pax_headers = headers
                tar.addfile(info, io.BytesIO(b"x"))
            return buffer.getvalue()

        base256_header = raw_header(
            "dir/file", tarfile.REGTYPE, size=1, mtime=b"\x80" + (1 << 70).to_bytes(11)
        )
        chained_gnulong = (
            b"".join(raw_header(f"h{i}", tarfile.GNUTYPE_LONGNAME) for i in range(400))
            + b"\x00" * 1024
        )
        chained_pax = (
            b"".join(raw_header(f"h{i}", tarfile.XHDTYPE) for i in range(400)) + b"\x00" * 1024
        )
        deep_path = "dir/" + "/".join(["a"] * 1000) + "/f"

        cases = (
            ("pax-mtime-overflow", pax_bytes({"mtime": "1e30"})),
            ("gnu-base256-mtime-overflow", base256_header + b"x" + b"\x00" * 1535),
            ("chained-gnulong", chained_gnulong),
            ("chained-pax", chained_pax),
            ("deep-pax-path", pax_bytes({"path": deep_path})),
            ("deep-path", pax_bytes({"path": "dir/" + "a/" * windows.MAX_DEPTH + "f"})),
            ("damaged-second-header", pax_bytes({})[:1024] + b"x" * 512 + b"\x00" * 1024),
        )
        for label, raw in cases:

            def powershell(
                script: str, data: dict[str, str], *, payload: bytes = raw
            ) -> dict[str, Any]:
                if windows.PACK not in script:
                    return real_powershell(script, data)
                self.backend.host(data["archive"]).write_bytes(payload)
                return {"exitcode": 0}

            with (
                self.subTest(case=label),
                mock.patch.object(self.backend, "powershell", side_effect=powershell),
            ):
                with self.assertRaises(SbxError) as refused:
                    self.sandboxes().copy(r"w:C:\out\dir", None)
                self.assertEqual(refused.exception.code, "agent-reply")
                self.assertEqual(list((self.paths.sandbox("w") / "xfer").iterdir()), [])

    def test_copy_out_refuses_headers_that_fill_memory(self) -> None:
        """Each archive is valid to its end, so only the limit on its headers can refuse it."""
        self.create()
        (self.backend.drive / "out" / "dir").mkdir(parents=True)
        real_powershell = self.backend.powershell
        end = raw_header("dir/file", tarfile.REGTYPE) + bytes(1024)

        def extension(kind: bytes, size: int) -> bytes:
            return raw_header("h", kind, size=size) + bytes(size)

        def records(*pairs: tuple[str, str]) -> bytes:
            body = b"".join(
                f"{len(key) + len(value) + 5:02d} {key}={value}\n".encode() for key, value in pairs
            )
            return raw_header("h", tarfile.XHDTYPE, size=len(body)) + body.ljust(512, b"\0")

        sparse_map = records(("GNU.sparse.major", "1"), ("GNU.sparse.minor", "0"))
        half = windows.MAX_EXTENSION // 2
        cases = (
            *(
                (
                    f"huge-{kind!r}",
                    extension(kind, windows.MAX_EXTENSION + 512) + end,
                    "agent-reply",
                    "extension headers of",
                )
                for kind in (tarfile.XHDTYPE, tarfile.SOLARIS_XHDTYPE, tarfile.GNUTYPE_LONGNAME)
            ),
            (
                "chained",
                extension(tarfile.XHDTYPE, half) * 2 + end,
                "agent-reply",
                "extension headers of",
            ),
            (
                "second-member",
                end[:512] + extension(tarfile.XHDTYPE, windows.MAX_EXTENSION + 512) + end,
                "agent-reply",
                "extension headers of",
            ),
            ("global", extension(tarfile.XGLTYPE, 512) + end, "agent-reply", "global extension"),
            (
                "gnu-sparse",
                raw_header("dir/sparse", tarfile.GNUTYPE_SPARSE) + end,
                "path-denied",
                "not a plain file",
            ),
            (
                "pax-sparse-map",
                sparse_map
                + raw_header("dir/sparse", tarfile.REGTYPE, size=512)
                + b"1\n0\n0\n".ljust(512, b"\0")
                + end,
                "path-denied",
                "not a plain file",
            ),
        )
        for label, raw, code, message in cases:

            def powershell(
                script: str, data: dict[str, str], *, payload: bytes = raw
            ) -> dict[str, Any]:
                if windows.PACK not in script:
                    return real_powershell(script, data)
                self.backend.host(data["archive"]).write_bytes(payload)
                return {"exitcode": 0}

            with (
                self.subTest(case=label),
                mock.patch.object(self.backend, "powershell", side_effect=powershell),
            ):
                with self.assertRaises(SbxError) as refused:
                    self.sandboxes().copy(r"w:C:\out\dir", None)
                self.assertEqual(refused.exception.code, code)
                self.assertIn(message, str(refused.exception))
                self.assertEqual(list((self.paths.sandbox("w") / "xfer").iterdir()), [])

    def test_listed_members_are_limited_and_keep_no_extension_data(self) -> None:
        """Members stop at the entry and name limits, and lose what extraction ignores."""

        def check(count: int) -> list[tarfile.TarInfo]:
            members = [tarfile.TarInfo("dir/f") for _ in range(count)]
            for member in members:
                member.pax_headers = {"comment": "x"}
                member.uname = "x"
            return windows._check_members(members, "dir", 1 << 20, 512)  # noqa: SLF001  # pyright: ignore[reportPrivateUsage]

        self.assertEqual([(m.pax_headers, m.uname) for m in check(2)], [({}, "")] * 2)
        with mock.patch.object(windows, "MAX_ENTRIES", 2), self.assertRaises(SbxError) as refused:
            check(3)
        self.assertIn("more than 2 entries", str(refused.exception))
        with mock.patch.object(windows, "MAX_NAMES", 100), self.assertRaises(SbxError) as refused:
            check(3)
        self.assertIn("names in the guest archive", str(refused.exception))

    def test_implied_directories_count_against_the_budget_and_the_entry_limit(self) -> None:
        """Parents an archive does not list cost a block each, once, and are limited in number."""

        def check(room: int) -> None:
            members = [tarfile.TarInfo(f"dir/{i}/a/b/f") for i in range(2)]
            windows._check_members(members, "dir", room, 512)  # noqa: SLF001  # pyright: ignore[reportPrivateUsage]

        # Two empty files, and the directories dir, 0, 0/a, 0/a/b, 1, 1/a and 1/a/b.
        check(9 * 512)
        with self.assertRaises(SbxError) as refused:
            check(9 * 512 - 1)
        self.assertEqual(refused.exception.code, "disk-full")
        with (
            mock.patch.object(windows, "MAX_ENTRIES", 8),
            self.assertRaises(SbxError) as refused,
        ):
            check(1 << 20)
        self.assertEqual(refused.exception.code, "agent-reply")

    def test_gc_prunes_superseded_exports(self) -> None:
        """Pruning keeps the newest export and any a sandbox uses, and skips partial ones."""
        older, used = (self.base_dir / version for version in VERSIONS)
        self.create()
        (self.base_dir / "20261003T000000Z" / windows.TPM).mkdir(parents=True)
        superseded = "superseded export"
        self.assertEqual(
            self.sandboxes().gc(dry_run=True), [GcAction(f"win11/{VERSIONS[0]}", superseded)]
        )
        self.assertTrue(older.exists())
        self.sandboxes().gc(dry_run=False)
        self.assertFalse(older.exists())
        self.assertTrue(used.exists())
        self.sandboxes().destroy("w")
        self.assertEqual(
            self.sandboxes().gc(dry_run=False), [GcAction(f"win11/{VERSIONS[1]}", superseded)]
        )
        self.assertTrue((self.base_dir / ".partial-20261003T000000Z").exists())
        listing = self.sandboxes().base_list()
        self.assertEqual(listing[-1]["versions"], ["20261003T000000Z"])


if __name__ == "__main__":
    unittest.main()
