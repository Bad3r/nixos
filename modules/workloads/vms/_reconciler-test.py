# Copyright (c) 2026 Bad3r
"""Check that _reconciler.py handles missing sources across staged media states."""

import hashlib
import importlib.util
import io
import json
import sys
import tempfile
import types
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

sys.modules["libvirt"] = types.SimpleNamespace(
    libvirtError=Exception,
    VIR_NETWORK_SECTION_IP_DHCP_HOST=0,
    VIR_NETWORK_SECTION_DNS_HOST=1,
)
spec = importlib.util.spec_from_file_location("reconciler", sys.argv[1])
if spec is None or spec.loader is None:
    msg = f"cannot load {sys.argv[1]}"
    raise SystemExit(msg)
reconciler = importlib.util.module_from_spec(spec)
spec.loader.exec_module(reconciler)


def expect(condition: object, what: str, /) -> None:
    """Fail the check with a message; assert statements vanish under -O."""
    if not condition:
        raise AssertionError(what)


def run_stage(
    manifest_data: dict[str, dict[str, str]],
    media_dir: Path,
    manifest_path: Path,
) -> str:
    """Write a manifest, run stage_media, and return stdout."""
    manifest_path.write_text(json.dumps(manifest_data))
    output = io.StringIO()
    with redirect_stdout(output):
        reconciler.stage_media(manifest_path, media_dir, "unused")
    return output.getvalue()


def check_wrong_source_hash(root: Path, media_dir: Path, manifest_path: Path) -> None:
    """A source with the wrong hash fails and removes only an outdated copy."""
    target = media_dir / "installer"
    source = root / "source.iso"
    source.write_bytes(b"new")
    digest = (hashlib.sha256(b"new").hexdigest(), source.stat().st_mtime_ns)
    manifest = {"installer": {"source": str(source), "sha256": hashlib.sha256(b"v2").hexdigest()}}
    for staged, kept in ((b"v1", False), (b"v2", True)):
        target.write_bytes(staged)
        raised = False
        with (
            patch.object(reconciler, "copy_as_owner", return_value=digest),
            patch.object(reconciler, "restore_ownership"),
        ):
            try:
                run_stage(manifest, media_dir, manifest_path)
            except reconciler.ReconcileError:
                raised = True
        expect(raised, "a source with the wrong hash did not fail")
        expect(target.exists() == kept, f"staged copy {staged!r}: expected kept={kept}")


def check_failure_isolation(root: Path, media_dir: Path, manifest_path: Path) -> None:
    """A failed copy names every failure, drops outdated copies and still prunes."""
    source = root / "source.iso"
    source.write_bytes(b"new")
    wanted = hashlib.sha256(b"v2").hexdigest()
    manifest = {
        "a-pinned": {"source": str(source), "sha256": wanted},
        "b-pinned": {"source": str(source), "sha256": wanted},
        "c-unpinned": {"source": str(source)},
    }
    for name in (*manifest, "undeclared"):
        (media_dir / name).write_bytes(b"v1")
    message = ""
    with (
        patch.object(reconciler, "copy_as_owner", side_effect=OSError("disk full")),
        patch.object(reconciler, "restore_ownership"),
    ):
        try:
            run_stage(manifest, media_dir, manifest_path)
        except reconciler.ReconcileError as error:
            message = str(error)
    expected = "; ".join(f"{name}: disk full" for name in manifest)
    expect(message == expected, f"failures not all reported: {message!r}")
    left = [entry.name for entry in media_dir.iterdir()]
    expect(left == ["c-unpinned"], f"unexpected staged files: {left}")
    (media_dir / "c-unpinned").unlink()


def check_present_sources(root: Path, media_dir: Path, manifest_path: Path) -> None:
    """Exercise stage_media for present sources that cannot be staged."""
    check_wrong_source_hash(root, media_dir, manifest_path)
    check_failure_isolation(root, media_dir, manifest_path)


def main() -> None:
    """Exercise stage_media for missing sources across staged file states."""
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        media_dir = root / "media"
        media_dir.mkdir()
        manifest_path = root / "manifest.json"
        missing_source = str(root / "missing.iso")
        target = media_dir / "installer"

        # 1. Mismatched sha256 is removed with a warning.
        target.write_bytes(b"v1")
        out = run_stage(
            {"installer": {"source": missing_source, "sha256": hashlib.sha256(b"v2").hexdigest()}},
            media_dir,
            manifest_path,
        )
        expect(not target.exists(), "stale file with mismatched sha256 was kept")
        expect("removed stale staged file" in out, f"missing stale warning: {out!r}")

        # A missing source leaves the declared, unpinned copy available to QEMU.
        target.write_bytes(b"v1")
        with patch.object(reconciler, "restore_ownership") as restored:
            out = run_stage({"installer": {"source": missing_source}}, media_dir, manifest_path)
        expect(target.read_bytes() == b"v1", "declared medium was lost")
        restored.assert_called_once()
        expect("without a declared SHA-256" in out, "silent fallback to an unpinned copy")
        target.unlink()

        # 3. Staged symlink is removed when source is missing.
        other = root / "other"
        other.write_bytes(b"v2")
        target.symlink_to(other)
        run_stage(
            {"installer": {"source": missing_source, "sha256": hashlib.sha256(b"v2").hexdigest()}},
            media_dir,
            manifest_path,
        )
        expect(not target.is_symlink() and not target.exists(), "staged symlink was kept")
        expect(other.exists(), "symlink target was deleted")

        # 4. Staged directory raises ReconcileError.
        target.mkdir()
        raised = False
        try:
            run_stage(
                {
                    "installer": {
                        "source": missing_source,
                        "sha256": hashlib.sha256(b"v2").hexdigest(),
                    }
                },
                media_dir,
                manifest_path,
            )
        except reconciler.ReconcileError:
            raised = True
        expect(raised, "staged directory did not raise ReconcileError")
        target.rmdir()

        # 5. Matching sha256 regular file is kept and ownership check runs.
        target.write_bytes(b"v2")
        restored: list[Path] = []
        original_restore = reconciler.restore_ownership
        reconciler.restore_ownership = lambda path, _st: restored.append(path)
        try:
            out = run_stage(
                {
                    "installer": {
                        "source": missing_source,
                        "sha256": hashlib.sha256(b"v2").hexdigest(),
                    }
                },
                media_dir,
                manifest_path,
            )
        finally:
            reconciler.restore_ownership = original_restore
        expect(target.exists() and target.read_bytes() == b"v2", "verified staged file was removed")
        expect(restored == [target], f"restore_ownership was not called: {restored!r}")
        expect("is not staged" not in out, f"unexpected missing warning for verified file: {out!r}")

        # 6. Absent staged file remains absent without error.
        target.unlink()
        out = run_stage(
            {"installer": {"source": missing_source, "sha256": hashlib.sha256(b"v2").hexdigest()}},
            media_dir,
            manifest_path,
        )
        expect(not target.exists(), "absent file unexpectedly appeared")
        expect("is not staged" in out, f"missing not-staged warning: {out!r}")

        check_present_sources(root, media_dir, manifest_path)


if __name__ == "__main__":
    main()
