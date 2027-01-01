# Copyright (c) 2026 Bad3r
"""Keep the project trust that Codex saves to its generated config.toml.

Codex records a trusted folder in config.toml, which the launcher rebuilds when
an input changes. Before a rebuild, copy what Codex added since the last one to
trusted-projects.toml, the mutable input for project trust.
"""

import json
import shutil
import sys
import tempfile
import tomllib
from pathlib import Path
from typing import TYPE_CHECKING

import tomlkit
from tomlkit.exceptions import TOMLKitError
from tomlkit.items import InlineTable

if TYPE_CHECKING:
    from typing import Any

# _wrapper.sh reads the hash.
HASH = "# codex-wrapper inputs: "
TRUST = "# codex-wrapper trust: "


def _levels(config: dict[str, Any]) -> dict[str, str]:
    projects = config.get("projects")
    if not isinstance(projects, dict):
        return {}
    return {
        path: entry["trust_level"]
        for path, entry in projects.items()
        if isinstance(entry, dict) and entry.get("trust_level") in ("trusted", "untrusted")
    }


def comment(prefix: str, value: dict[str, Any]) -> str:
    """Return a comment line for config.toml that recorded() can read back."""
    # TOML allows no DEL in a comment, and JSON leaves it as is.
    data = json.dumps(value, sort_keys=True).replace("\x7f", "\\u007f")
    return f"{prefix}{data}\n"


def record(input_hash: str, merged: dict[str, Any]) -> str:
    """Return the comments that end config.toml: its input hash and the trust in it.

    Codex keeps comments when it edits the file. They belong in the file itself so
    that they always describe the version Codex or a concurrent launch wrote last.
    """
    return f"\n{HASH}{input_hash}\n{comment(TRUST, _levels(merged))}"


def recorded(text: str, prefix: str) -> dict[str, Any] | None:
    """Return what the comment with this prefix holds, or None without a usable one."""
    for line in text.splitlines():
        if line.startswith(prefix):
            known = json.loads(line.removeprefix(prefix))
            return known if isinstance(known, dict) else None
    return None


def _replace(path: Path, text: str) -> None:
    target = path.resolve()
    with tempfile.NamedTemporaryFile(
        "w", encoding="utf-8", dir=target.parent, prefix=f"{target.name}.", delete=False
    ) as tmp:
        temp = Path(tmp.name)
        try:
            tmp.write(text)
            tmp.flush()
            if target.exists():
                shutil.copymode(target, temp)
            temp.replace(target)
        except OSError:
            temp.unlink(missing_ok=True)
            raise


def _add_trust(
    path: Path, saved: dict[str, str], known: dict[str, str], inputs: dict[str, str]
) -> None:
    text = path.read_text(encoding="utf-8") if path.exists() else ""
    document = tomlkit.parse(text)
    user = _levels(document.unwrap())
    new = {
        project: level
        for project, level in saved.items()
        if level not in (known.get(project), inputs.get(project))
        # An edit to the user's file since the last merge wins over Codex's entry.
        and (project not in user or user[project] == known.get(project))
    }
    if not new:
        return

    projects = document.setdefault("projects", tomlkit.table(is_super_table=True))
    entry = tomlkit.inline_table if isinstance(projects, InlineTable) else tomlkit.table
    for project, level in new.items():
        if project not in projects:
            projects[project] = entry()
        projects[project]["trust_level"] = level
    updated = tomlkit.dumps(document)
    if _levels(tomllib.loads(updated)) != user | new:
        msg = f"could not add entries to {path}"
        raise ValueError(msg)
    _replace(path, updated)


def save_trust(home: Path, merged: dict[str, Any]) -> None:
    """Copy trust that Codex saved to config.toml into trusted-projects.toml.

    ``merged`` is the configuration the current inputs produce. An entry the
    launcher wrote itself is not copied, so removing it from an input still
    revokes it.
    """
    try:
        text = (home / "config.toml").read_text(encoding="utf-8")
        saved = _levels(tomllib.loads(text))
        # Without a record, every entry the inputs lack is Codex's.
        known = recorded(text, TRUST) or {}
    except FileNotFoundError:
        return
    except (OSError, ValueError) as exc:
        print(f"codex-wrapper: WARNING: no project trust kept: {exc}", file=sys.stderr)
        return

    inputs = _levels(merged)
    try:
        _add_trust(home / "trusted-projects.toml", saved, known, inputs)
    except (OSError, ValueError, TOMLKitError) as exc:
        print(f"codex-wrapper: WARNING: project trust not kept: {exc}", file=sys.stderr)
