#!/usr/bin/env python3
# Copyright (c) 2026 Bad3r

"""Update the vendored Gecko Violentmonkey userscripts from their branches."""

import fcntl
import os
import re
import shutil
import signal
import sys
from contextlib import ExitStack
from datetime import datetime
from pathlib import Path
from tempfile import mkdtemp
from typing import Any, cast
from urllib.parse import urlencode


def _flake_root(start: Path) -> Path:
    """Walk up from ``start`` until ``flake.nix`` is found."""
    for parent in [start, *start.parents]:
        if (parent / "flake.nix").is_file():
            return parent
    msg = f"Could not find flake.nix above {start}"
    raise RuntimeError(msg)


FLAKE_ROOT = _flake_root(Path(__file__).resolve().parent)
sys.path.insert(0, str(FLAKE_ROOT / "scripts"))

from updater import (  # noqa: E402
    fetch_json,
    fetch_text,
    load_hashes,
    save_hashes,
)

PINS_FILE = FLAKE_ROOT / "modules" / "browsers" / "_gecko-userscripts.json"
META_BLOCK_RE = re.compile(
    r"(?:^|\n).*?//[\x20\t]*==UserScript==(?P<body>[\s\S]*?\n).*?//[\x20\t]*==/UserScript=="
)
META_ITEM_RE = re.compile(r"(?:^|\n).*?//[\x20\t]*@(?P<key>\S+)(?P<value>.*)")

SIGNALS = (signal.SIGINT, signal.SIGQUIT, signal.SIGTERM, signal.SIGHUP)

LIST_KEYS = {
    "include",
    "exclude",
    "match",
    "excludeMatch",
    "require",
    "grant",
}


def camel_case_meta_key(key: str) -> str:
    """Convert userscript metadata keys to Violentmonkey's storage keys."""
    result = key.replace("-", "_")
    while "_" in result:
        left, right = result.split("_", 1)
        result = left + right[:1].upper() + right[1:]
    return result


def parse_userscript_meta(code: str) -> dict[str, Any]:
    """Parse a userscript metadata block into Violentmonkey's JSON shape."""
    match = META_BLOCK_RE.search(code)
    if match is None:
        msg = "Could not find a ==UserScript== metadata block"
        raise RuntimeError(msg)

    meta: dict[str, Any] = {
        "include": [],
        "exclude": [],
        "match": [],
        "excludeMatch": [],
        "require": [],
        "grant": [],
        "resources": {},
    }

    for item in META_ITEM_RE.finditer(match.group("body")):
        key = camel_case_meta_key(item.group("key"))
        value = item.group("value").strip()

        if key == "resource":
            match value.split(maxsplit=1):
                case [name, url]:
                    cast("dict[str, str]", meta["resources"])[name] = url
                case _:
                    pass
            continue

        if key in LIST_KEYS:
            cast("list[str]", meta[key]).append(value)
            continue

        if key in meta:
            current = meta[key]
            if isinstance(current, list):
                cast("list[str]", current).append(value)
            continue

        meta[key] = value

    name = meta.get("name")
    if not isinstance(name, str) or not name:
        msg = "Userscript metadata is missing @name"
        raise RuntimeError(msg)

    return meta


def github_path_commit(repo: str, branch: str, path: str) -> dict[str, Any]:
    """Fetch the latest commit on ``branch`` that changed ``path``."""
    query = urlencode({"sha": branch, "path": path, "per_page": "1"})
    url = f"https://api.github.com/repos/{repo}/commits?{query}"
    commits = cast("list[dict[str, Any]]", fetch_json(url))
    if not commits:
        msg = f"No commits found for {repo}:{branch}:{path}"
        raise RuntimeError(msg)
    return commits[0]


def raw_github_url(repo: str, rev: str, path: str) -> str:
    """Build a raw.githubusercontent.com URL that the branch cache cannot stale."""
    return f"https://raw.githubusercontent.com/{repo}/{rev}/{path}"


def date_to_epoch_ms(value: str) -> int:
    """Convert a GitHub ISO timestamp to epoch milliseconds."""
    return int(datetime.fromisoformat(value).timestamp() * 1000)


def update_pin(name: str, pin: dict[str, Any]) -> tuple[dict[str, Any], str]:
    """Refresh one userscript from the head of its branch.

    The commit is not recorded: a rebased fork branch gets new commit ids for
    the same content, and the vendored source file is what Nix reads.
    """
    repo = cast("str", pin["repo"])
    branch = cast("str", pin["branch"])
    path = cast("str", pin["path"])

    commit = github_path_commit(repo, branch, path)
    latest_rev = cast("str", commit["sha"])
    commit_date = cast("str", commit["commit"]["author"]["date"])
    code = fetch_text(raw_github_url(repo, latest_rev, path))
    latest_meta = parse_userscript_meta(code)

    print(f"{name}: {repo} {branch} at {latest_rev[:12]} ({commit_date})")

    new_pin = {
        **pin,
        "updatedAt": date_to_epoch_ms(commit_date),
        "meta": latest_meta,
    }
    return new_pin, code


def stage_updates(
    stage: Path, pins: dict[str, Any], updates: dict[str, tuple[dict[str, Any], str]]
) -> dict[Path, Path]:
    """Write the replacement files off to the side."""
    replacements: dict[Path, Path] = {}
    pins_changed = False

    for index, (name, (new_pin, code)) in enumerate(updates.items()):
        pin = pins[name]
        target = PINS_FILE.parent / pin["sourceFile"]
        if not target.exists() or target.read_text() != code:
            staged = stage / f"source-{index}"
            staged.write_text(code)
            replacements[target] = staged
        if new_pin != pin:
            pins[name] = new_pin
            pins_changed = True

    if pins_changed:
        staged = stage / "pins.json"
        save_hashes(staged, pins)
        replacements[PINS_FILE] = staged
    return replacements


def publish(replacements: dict[Path, Path], rollback: ExitStack) -> None:
    """Publish the pin file last and record how to undo each completed replacement."""
    for target, staged in replacements.items():
        if target.exists():
            backup = staged.with_suffix(".original") / target.name
            backup.parent.mkdir()
            backup.hardlink_to(target)
            staged.chmod(target.stat().st_mode)
            staged.replace(target)
            rollback.callback(backup.replace, target)
        else:
            staged.replace(target)
            rollback.callback(target.unlink)


def main() -> None:
    """Update all Gecko userscripts under one writer lock."""
    with ExitStack() as resources:
        directory = os.open(PINS_FILE.parent, os.O_RDONLY | os.O_DIRECTORY)
        resources.callback(os.close, directory)
        fcntl.flock(directory, fcntl.LOCK_EX)
        pins = load_hashes(PINS_FILE)
        updates = {name: update_pin(name, pin) for name, pin in pins.items()}
        # Only local work is left. A signal waits for it, so it leaves neither
        # a stage directory nor a new source beside the old pins.
        mask = signal.pthread_sigmask(signal.SIG_BLOCK, SIGNALS)
        resources.callback(signal.pthread_sigmask, signal.SIG_SETMASK, mask)
        stage = Path(mkdtemp(prefix=".gecko-update-", dir=PINS_FILE.parent))
        cleanup = resources.enter_context(ExitStack())
        cleanup.callback(shutil.rmtree, stage)
        replacements = stage_updates(stage, pins, updates)
        rollback = ExitStack()
        try:
            publish(replacements, rollback)
        except BaseException:
            try:
                rollback.close()
            except BaseException as error:
                cleanup.pop_all()
                error.add_note(f"Rollback incomplete. Recover the original files from {stage}")
                raise
            raise
    print("Updated" if replacements else "Already up to date")


if __name__ == "__main__":
    main()
