"""Shared helpers for the duplicati-r2-tools binaries.

Houses the slug -> SQLite resolution, snapshot lookup, path normalization,
exit-code conventions, and small formatting utilities that both
``duplicati-r2-list`` (Cut A) and ``duplicati-r2-extract`` (Cut B) depend on.
The two front-ends import everything they share from this module so behaviour
stays consistent across binaries.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import signal
import sqlite3
import sys
import tempfile
import urllib.parse
from collections.abc import Callable
from datetime import datetime, timezone
from typing import NoReturn

DEFAULT_CONFIG = "/run/duplicati-r2/config.json"
DEFAULT_STATE_DIR = "/var/lib/duplicati-r2"
SCHEMA_SLUG_RE = re.compile(r"[^A-Za-z0-9_\-]")
SUPPORTED_SCHEMA_VERSIONS = {19, 22}
# Sentinel BlocksetIDs from Duplicati's Library/Main/Database/LocalDatabase.cs.
# Used to identify directory and symlink entries that have no row in Blockset.
FOLDER_BLOCKSET_ID = -100
SYMLINK_BLOCKSET_ID = -200

EXIT_USAGE = 64
EXIT_DATA_ERR = 65
EXIT_OPEN_ERR = 66

PROG_NAME = "duplicati-r2-tools"


def set_program_name(name: str) -> None:
    """Override the prefix used by ``warn``/``fail`` for diagnostics."""
    global PROG_NAME
    PROG_NAME = name


def warn(msg: str) -> None:
    print(f"{PROG_NAME}: {msg}", file=sys.stderr)


def fail(msg: str, code: int = EXIT_OPEN_ERR) -> NoReturn:
    warn(msg)
    sys.exit(code)


def exit_on_signals() -> None:
    """Exit through SystemExit, so that an interrupted run removes its temporary files.

    Later signals are ignored, so that they cannot interrupt that cleanup.
    """
    signals = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)

    def terminate(received: int, _frame: object) -> None:
        for signum in signals:
            signal.signal(signum, signal.SIG_IGN)
        sys.exit(128 + received)

    # An ignored signal stays ignored: nohup relies on it.
    for signum in signals:
        if signal.getsignal(signum) != signal.SIG_IGN:
            signal.signal(signum, terminate)


def run(main: Callable[[], int]) -> NoReturn:
    try:
        sys.exit(main())
    except SystemExit as exc:
        if exc.code in (128 + signal.SIGINT, 128 + signal.SIGPIPE):
            # A shell stops its loop or script only when SIGINT ended the tool.
            # SIGPIPE also skips Python's last flush, which would fail again.
            signum = exc.code - 128
            signal.signal(signum, signal.SIG_DFL)
            signal.raise_signal(signum)
        raise


def sanitize_slug(slug: str) -> str:
    return SCHEMA_SLUG_RE.sub("-", slug)


def normalize_query_path(value: str) -> str:
    """Canonicalize a user-supplied path before SQL exact-match.

    Duplicati's File.Path column stores canonical absolute paths. Inputs like
    `/data//foo`, `/data/./foo`, or a bare `data/foo` would miss the match
    without this step. POSIX preserves a leading `//` through
    `os.path.normpath`; collapse it so it does not survive into the query.
    `..` segments are rejected (rather than lexically resolved) so callers
    do not silently get metadata for an ancestor directory. A trailing `/` in
    the input is preserved, since Duplicati stores directory entries with a
    trailing `/` in `File.Path` and dropping it would miss the exact match.
    """
    if not value:
        fail("path argument is empty", EXIT_USAGE)
    if any(part == ".." for part in value.split("/")):
        fail(f"path '{value}' contains '..' segments; pass a canonical path", EXIT_USAGE)
    norm = os.path.normpath(value)
    if norm.startswith("//") and not norm.startswith("///"):
        norm = norm[1:]
    if not norm.startswith("/"):
        norm = "/" + norm
    if value.endswith("/") and not norm.endswith("/"):
        norm += "/"
    return norm


def parse_snapshot(value: str | None) -> tuple[str, int | str] | None:
    """Translate --snapshot into a typed selector.

    Returns None for "latest" or unset. Otherwise yields ("id", int) for a
    bare integer or ("at_or_before", iso_str) for a timestamp.
    """
    if value is None or value == "latest":
        return None
    if value.isdigit():
        return ("id", int(value))
    return ("at_or_before", value)


def iso_utc(epoch: int | None) -> str:
    if epoch is None:
        return "-"
    return (
        datetime.fromtimestamp(epoch, tz=timezone.utc)
        .isoformat(timespec="seconds")
        .replace("+00:00", "Z")
    )


def human_size(n: int | None) -> str:
    if n is None:
        return "-"
    units = ["B", "K", "M", "G", "T", "P"]
    value = float(n)
    idx = 0
    while value >= 1024 and idx < len(units) - 1:
        value /= 1024.0
        idx += 1
    if idx == 0:
        return f"{int(value)}{units[idx]}"
    return f"{value:.1f}{units[idx]}"


def load_manifest(config_path: str) -> dict | None:
    try:
        with open(config_path, "r", encoding="utf-8") as fh:
            data = json.load(fh)
    except FileNotFoundError:
        warn(f"manifest {config_path} not found; using default stateDir")
        return None
    except PermissionError:
        warn(f"manifest {config_path} not readable by uid={os.getuid()}; using default stateDir")
        return None
    except (OSError, json.JSONDecodeError) as exc:
        fail(f"failed to read {config_path}: {exc}")
    if not isinstance(data, dict):
        fail(f"manifest {config_path} is not a JSON object")
    return data


def resolve_db_path(args: argparse.Namespace) -> str:
    if getattr(args, "db", None):
        return args.db

    slug = args.slug
    config_path = (
        getattr(args, "config", None) or os.environ.get("DUPLICATI_R2_CONFIG") or DEFAULT_CONFIG
    )
    manifest = load_manifest(config_path)

    state_dir = DEFAULT_STATE_DIR
    target_state_dir: str | None = None
    if manifest is not None:
        if isinstance(manifest.get("stateDir"), str):
            state_dir = manifest["stateDir"]
        targets = manifest.get("targets")
        if not isinstance(targets, dict) or slug not in targets:
            fail(f"unknown target '{slug}' in {config_path}", EXIT_USAGE)
        target = targets[slug]
        if isinstance(target, dict):
            if target.get("enable") is False:
                fail(f"target '{slug}' is disabled in {config_path}")
            if isinstance(target.get("stateDir"), str):
                target_state_dir = target["stateDir"]

    db_slug = sanitize_slug(slug)
    db_filename = f"duplicati-r2-{db_slug}.sqlite"

    if manifest is not None:
        effective_state_dir = target_state_dir or state_dir
        return os.path.join(effective_state_dir, db_filename)

    # Manifest unreadable (typically mode 0400 on /run/duplicati-r2/config.json).
    # The backup script resolves db_path from the per-target .stateDir when the
    # manifest provides one, otherwise from the top-level .stateDir, so probe
    # the candidate locations rooted at the default state dir before failing.
    # The module names a per-target directory after the key. A directory named
    # after the slug can belong to another target.
    candidates = [
        os.path.join(state_dir, slug, db_filename),
        os.path.join(state_dir, db_filename),
    ]
    for candidate in candidates:
        if os.path.exists(candidate):
            return candidate
    warn(f"no database found at any fallback candidate: {', '.join(candidates)}")
    return candidates[0]


# The file could not be read now, which says nothing about its content.
_UNREADABLE = {
    sqlite3.SQLITE_BUSY,
    sqlite3.SQLITE_CANTOPEN,
    sqlite3.SQLITE_IOERR,
    sqlite3.SQLITE_LOCKED,
    sqlite3.SQLITE_PERM,
    sqlite3.SQLITE_READONLY,
}


# A WAL database needs its -shm file even for reads. SQLite reports these when
# the file is missing and the directory doesn't let this user create it.
_NEEDS_COPY = {sqlite3.SQLITE_CANTOPEN, sqlite3.SQLITE_READONLY}
_COPY_ATTEMPTS = 5


def _connect(db_path: str) -> tuple[sqlite3.Connection, sqlite3.Row | None]:
    quoted = urllib.parse.quote(os.path.abspath(db_path))
    conn = sqlite3.connect(f"file:{quoted}?mode=ro", uri=True, isolation_level=None)
    try:
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA query_only = ON")
        return conn, conn.execute("SELECT Version FROM Version").fetchone()
    except BaseException:
        conn.close()
        raise


def _file_state(path: str) -> tuple[int, int, int] | None:
    try:
        info = os.stat(path)
    except FileNotFoundError:
        return None
    return info.st_ino, info.st_size, info.st_mtime_ns


def _connect_private_copy(db_path: str) -> tuple[sqlite3.Connection, sqlite3.Row | None] | None:
    """Open a copy that only this user can read, and delete it once it is open.

    SQLite keeps the deleted files open. Only a SIGKILL during the copy itself
    can leave the directory behind. Returns None if the source changed meanwhile.
    """
    wal_path = f"{db_path}-wal"
    before = _file_state(db_path), _file_state(wal_path)
    # mkdtemp creates the directory with mode 0700.
    with tempfile.TemporaryDirectory(prefix="duplicati-r2-") as directory:
        copy = os.path.join(directory, "db.sqlite")
        shutil.copyfile(db_path, copy)
        if before[1] is not None:
            try:
                shutil.copyfile(wal_path, f"{copy}-wal")
            except FileNotFoundError:
                return None
        # A backup that started meanwhile can leave the copy half old, half new.
        if before != (_file_state(db_path), _file_state(wal_path)):
            return None
        return _connect(copy)


def _connect_or_copy(db_path: str) -> tuple[sqlite3.Connection, sqlite3.Row | None]:
    for _ in range(_COPY_ATTEMPTS):
        # Tried again after a changed copy: the backup behind the change keeps -shm in place.
        try:
            return _connect(db_path)
        except sqlite3.OperationalError as exc:
            # A copy without its rollback journal could hold half a transaction.
            if exc.sqlite_errorcode & 0xFF not in _NEEDS_COPY or os.path.exists(
                f"{db_path}-journal"
            ):
                raise
        opened = _connect_private_copy(db_path)
        if opened is not None:
            return opened
    raise OSError(f"it kept changing during {_COPY_ATTEMPTS} attempts to copy it")


def open_db(db_path: str) -> sqlite3.Connection:
    if not os.path.exists(db_path):
        fail(f"database not found: {db_path}")
    try:
        conn, version_row = _connect_or_copy(db_path)
    except OSError as exc:
        fail(f"{db_path} cannot be copied: {exc}")
    except sqlite3.DatabaseError as exc:
        # The low byte of an extended result code is its primary code.
        unreadable = exc.sqlite_errorcode & 0xFF in _UNREADABLE
        fail(
            f"{db_path} cannot read schema version: {exc}",
            EXIT_OPEN_ERR if unreadable else EXIT_DATA_ERR,
        )
    if version_row is None:
        fail(f"{db_path} missing Version row", EXIT_DATA_ERR)
    if version_row["Version"] not in SUPPORTED_SCHEMA_VERSIONS:
        fail(
            f"{db_path} schema version {version_row['Version']!r} is not in supported set {sorted(SUPPORTED_SCHEMA_VERSIONS)}",
            EXIT_DATA_ERR,
        )
    return conn


def resolve_snapshot(
    conn: sqlite3.Connection, selector: tuple[str, int | str] | None
) -> sqlite3.Row | None:
    if selector is None:
        return conn.execute(
            "SELECT ID, Timestamp, IsFullBackup FROM Fileset ORDER BY Timestamp DESC LIMIT 1"
        ).fetchone()
    kind, value = selector
    if kind == "id":
        row = conn.execute(
            "SELECT ID, Timestamp, IsFullBackup FROM Fileset WHERE ID = ?",
            (value,),
        ).fetchone()
        if row is None:
            fail(f"snapshot id {value} not found", EXIT_OPEN_ERR)
        return row
    try:
        ts = int(datetime.fromisoformat(str(value).replace("Z", "+00:00")).timestamp())
    except ValueError:
        fail(
            f"--snapshot {value!r} is neither an integer ID nor an ISO-8601 timestamp",
            EXIT_USAGE,
        )
    row = conn.execute(
        "SELECT ID, Timestamp, IsFullBackup FROM Fileset WHERE Timestamp <= ? ORDER BY Timestamp DESC LIMIT 1",
        (ts,),
    ).fetchone()
    if row is None:
        fail(f"no snapshot at or before {value!r}", EXIT_USAGE)
    return row


def exact_match_variants(value: str) -> tuple[str, str]:
    """Both forms an exact-match query should consider.

    Duplicati stores directory entries in `File.Path` with a trailing `/`
    (`/data/sub/`) and file entries without (`/data/one.txt`). An operator
    typing `stat <slug> /data/sub` (no slash) should still resolve, so the
    query probes both forms.
    """
    qpath = normalize_query_path(value)
    qpath_alt = qpath[:-1] if qpath.endswith("/") and len(qpath) > 1 else qpath + "/"
    return qpath, qpath_alt


def emit_rows(
    rows: list[dict],
    columns: list[tuple[str, str]],
    as_json: bool,
    stream: bool = False,
) -> None:
    if as_json:
        if stream:
            for row in rows:
                print(json.dumps(row, separators=(",", ":")))
        else:
            print(json.dumps(rows, indent=2))
        return
    if not rows:
        return
    widths = {key: len(label) for key, label in columns}
    for row in rows:
        for key, _ in columns:
            widths[key] = max(widths[key], len(str(row.get(key, ""))))
    header = "  ".join(label.ljust(widths[key]) for key, label in columns)
    print(header)
    print("  ".join("-" * widths[key] for key, _ in columns))
    for row in rows:
        print("  ".join(str(row.get(key, "")).ljust(widths[key]) for key, _ in columns))
