# Copyright (c) 2026 Bad3r
"""Merge managed theme, font, and layout keys into MarkText's preferences.json."""

from __future__ import annotations

import contextlib
import json
import os
import stat
import sys
import tempfile
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path

EXPECTED_ARGC = 3
MAX_ATTEMPTS = 3
DEFAULT_MODE = 0o600


@dataclass(frozen=True)
class MergeTarget:
    """Paths and desired keys for one preferences.json merge."""

    prefs_path: Path
    target: Path
    managed: dict


def _reject_constant(token: str) -> None:
    msg = f"non-standard JSON constant {token!r}"
    raise ValueError(msg)


def encode_preferences(data: dict) -> bytes:
    """Serialize preferences as strict 2-space-indented UTF-8 JSON matching MarkText."""
    return json.dumps(
        data,
        ensure_ascii=False,
        indent=2,
        allow_nan=False,
    ).encode("utf-8", errors="backslashreplace")


def decode_preferences(raw: bytes) -> dict:
    """Decode MarkText's preferences.json bytes into a dict, rejecting NaN/Infinity."""
    data = json.loads(raw.decode("utf-8"), parse_constant=_reject_constant)
    if not isinstance(data, dict):
        msg = "preferences.json root is not an object"
        raise TypeError(msg)
    return data


def same_value(actual: object, expected: object) -> bool:
    """Compare JSON values without treating Python bool and int (e.g. False == 0) as equal."""
    if isinstance(actual, bool) is not isinstance(expected, bool):
        return False
    return actual == expected


def atomic_write(target: Path, content: bytes, mode: int) -> None:
    """Write content atomically to target using a temp file in the same directory."""
    fd, tmp_name = tempfile.mkstemp(prefix=".preferences.json.", dir=target.parent)
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(content)
        tmp_path.chmod(mode)
        tmp_path.replace(target)
    except Exception:
        with contextlib.suppress(OSError):
            tmp_path.unlink()
        raise


def create_exclusive(target: Path, content: bytes, mode: int) -> bool:
    """Create target exclusively; return False if it already exists."""
    try:
        fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode)
    except FileExistsError:
        return False
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(content)
        target.chmod(mode)
    except Exception:
        with contextlib.suppress(OSError):
            target.unlink()
        raise
    return True


def backup_path_for(path: Path) -> Path:
    """Return a non-colliding .hm.bk backup path next to path."""
    stamp = datetime.now(tz=UTC).strftime("%Y%m%dT%H%M%S")
    candidate = path.with_name(f"{path.name}.{stamp}.hm.bk")
    counter = 0
    while candidate.is_symlink() or candidate.exists():
        counter += 1
        candidate = path.with_name(f"{path.name}.{stamp}-{counter}.hm.bk")
    return candidate


def _write_if_unchanged(
    ctx: MergeTarget,
    raw: bytes,
    mode: int,
    *,
    invalid_exc: Exception | None = None,
    payload: bytes | None = None,
) -> str:
    """Replace target only when its bytes still match raw; return 'done' or 'retry'."""
    if ctx.target.read_bytes() != raw:
        return "retry"
    if invalid_exc is not None:
        backup = backup_path_for(ctx.target)
        print(
            f"marktext: {ctx.prefs_path} is invalid ({invalid_exc}); moving it to {backup}",
            file=sys.stderr,
        )
        ctx.target.replace(backup)
        atomic_write(ctx.target, encode_preferences(ctx.managed), mode)
        return "done"
    atomic_write(ctx.target, payload or b"", mode)
    return "done"


def _attempt_merge(ctx: MergeTarget) -> str:
    """Run one read-merge-write pass; return 'done', 'retry', or 'error'."""
    try:
        mode = stat.S_IMODE(ctx.target.stat().st_mode)
        raw = ctx.target.read_bytes()
    except OSError as exc:
        print(f"marktext: failed to read {ctx.prefs_path}: {exc}", file=sys.stderr)
        return "error"

    try:
        data = decode_preferences(raw)
        if all(key in data and same_value(data[key], value) for key, value in ctx.managed.items()):
            return "done"
        status = _write_if_unchanged(
            ctx, raw, mode, payload=encode_preferences({**data, **ctx.managed})
        )
    except (UnicodeDecodeError, ValueError, TypeError) as exc:
        try:
            status = _write_if_unchanged(ctx, raw, mode, invalid_exc=exc)
        except OSError as write_exc:
            print(
                f"marktext: failed to recover {ctx.prefs_path}: {write_exc}",
                file=sys.stderr,
            )
            return "error"
    except OSError as exc:
        print(f"marktext: failed to write {ctx.prefs_path}: {exc}", file=sys.stderr)
        return "error"
    return status


def merge_preferences(prefs_path: Path, target: Path, managed: dict) -> int:
    """Merge managed keys into target with retry on concurrent modification."""
    ctx = MergeTarget(prefs_path=prefs_path, target=target, managed=managed)
    for attempt in range(1, MAX_ATTEMPTS + 1):
        status = _attempt_merge(ctx)
        if status == "done":
            return 0
        if status == "error":
            return 1
        print(
            f"marktext: {target} changed during attempt {attempt}; retrying",
            file=sys.stderr,
        )

    print(f"marktext: {target} kept changing; left as is", file=sys.stderr)
    return 1


def _ensure_config_and_create(config_dir: Path, prefs_path: Path, managed: dict) -> int | None:
    """Prepare config_dir and create prefs_path if missing; return exit code or None to merge."""
    try:
        config_dir.mkdir(parents=True, exist_ok=True)
        if (
            not prefs_path.is_symlink()
            and not prefs_path.exists()
            and create_exclusive(prefs_path, encode_preferences(managed), DEFAULT_MODE)
        ):
            return 0
        target = prefs_path.resolve()
        if not target.exists():
            atomic_write(prefs_path, encode_preferences(managed), DEFAULT_MODE)
            return 0
    except OSError as exc:
        print(f"marktext: failed to prepare {prefs_path}: {exc}", file=sys.stderr)
        return 1
    return None


def main(argv: list[str]) -> int:
    if len(argv) != EXPECTED_ARGC:
        print(f"usage: {argv[0]} <marktext-config-dir> <managed-json>", file=sys.stderr)
        return 2

    config_dir = Path(argv[1])
    managed = json.loads(Path(argv[2]).read_text(encoding="utf-8"))
    prefs_path = config_dir / "preferences.json"

    early = _ensure_config_and_create(config_dir, prefs_path, managed)
    if early is not None:
        return early
    return merge_preferences(prefs_path, prefs_path.resolve(), managed)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
