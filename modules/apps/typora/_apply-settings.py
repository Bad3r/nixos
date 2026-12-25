# Copyright (c) 2026 Bad3r
"""Merge managed theme keys into Typora's hex-encoded JSON profile.data."""

from __future__ import annotations

import contextlib
import json
import os
import stat
import sys
import tempfile
from datetime import UTC, datetime
from pathlib import Path

EXPECTED_ARGC = 3
MAX_ATTEMPTS = 3
DEFAULT_MODE = 0o600


def encode_profile(data: dict) -> bytes:
    """Encode a profile dict as lowercase hex-encoded UTF-8 JSON without trailing newline."""
    payload = json.dumps(data, ensure_ascii=False, separators=(",", ":"))
    return payload.encode("utf-8").hex().encode("ascii")


def decode_profile(raw: bytes) -> dict:
    """Decode Typora's hex-encoded JSON profile bytes into a dict."""
    text = raw.decode("ascii").strip()
    decoded = bytes.fromhex(text).decode("utf-8")
    data = json.loads(decoded)
    if not isinstance(data, dict):
        msg = "profile.data JSON root is not an object"
        raise TypeError(msg)
    return data


def atomic_write(target: Path, content: bytes, mode: int) -> None:
    """Write content atomically to target using a temp file in the same directory."""
    fd, tmp_name = tempfile.mkstemp(prefix=".profile.data.", dir=target.parent)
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


def backup_path_for(path: Path) -> Path:
    """Return a non-colliding .hm.bk backup path next to path."""
    stamp = datetime.now(tz=UTC).strftime("%Y%m%dT%H%M%S")
    candidate = path.with_name(f"{path.name}.{stamp}.hm.bk")
    counter = 0
    while candidate.is_symlink() or candidate.exists():
        counter += 1
        candidate = path.with_name(f"{path.name}.{stamp}-{counter}.hm.bk")
    return candidate


def desired_updates(data: dict, managed: dict) -> dict:
    """Compute keys to apply, keeping darkTheme in sync when present or enabled."""
    updates = dict(managed)
    if data.get("useSeparateDarkTheme") or "darkTheme" in data:
        updates["darkTheme"] = managed["theme"]
    return updates


def merge_profile(profile_path: Path, target: Path, managed: dict) -> int:
    """Merge managed keys into target with retry on concurrent modification."""
    for attempt in range(1, MAX_ATTEMPTS + 1):
        try:
            mode = stat.S_IMODE(target.stat().st_mode)
            raw = target.read_bytes()
        except OSError as exc:
            print(f"typora: failed to read {profile_path}: {exc}", file=sys.stderr)
            return 1

        try:
            data = decode_profile(raw)
        except (UnicodeDecodeError, ValueError, TypeError) as exc:
            backup = backup_path_for(profile_path)
            print(
                f"typora: {profile_path} is invalid ({exc}); moving it to {backup}",
                file=sys.stderr,
            )
            profile_path.replace(backup)
            atomic_write(profile_path, encode_profile(managed), DEFAULT_MODE)
            return 0

        updates = desired_updates(data, managed)
        if all(key in data and data[key] == value for key, value in updates.items()):
            return 0

        encoded = encode_profile({**data, **updates})

        # Re-read before replacing so a concurrent write by Typora triggers a retry.
        try:
            current_raw = target.read_bytes()
        except OSError as exc:
            print(f"typora: failed to verify {profile_path}: {exc}", file=sys.stderr)
            return 1

        if current_raw == raw:
            atomic_write(target, encoded, mode)
            return 0

        print(
            f"typora: {target} changed during attempt {attempt}; retrying",
            file=sys.stderr,
        )

    print(f"typora: {target} kept changing; left as is", file=sys.stderr)
    return 1


def main(argv: list[str]) -> int:
    if len(argv) != EXPECTED_ARGC:
        print(f"usage: {argv[0]} <typora-config-dir> <managed-json>", file=sys.stderr)
        return 2

    config_dir = Path(argv[1])
    managed = json.loads(Path(argv[2]).read_text(encoding="utf-8"))

    config_dir.mkdir(parents=True, exist_ok=True)
    profile_path = config_dir / "profile.data"

    if not profile_path.is_symlink() and not profile_path.exists():
        atomic_write(profile_path, encode_profile(managed), DEFAULT_MODE)
        return 0

    target = profile_path.resolve()
    if not target.exists():
        atomic_write(target, encode_profile(managed), DEFAULT_MODE)
        return 0

    if not os.access(target, os.R_OK):
        print(f"typora: cannot read {profile_path}", file=sys.stderr)
        return 1

    return merge_profile(profile_path, target, managed)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
