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


def _levels(config: dict[str, Any]) -> dict[str, str]:
    projects = config.get("projects")
    if not isinstance(projects, dict):
        return {}
    return {
        path: entry["trust_level"]
        for path, entry in projects.items()
        if isinstance(entry, dict) and entry.get("trust_level") in ("trusted", "untrusted")
    }


def record_trust(stamp: Path, merged: dict[str, Any]) -> None:
    """Add the trust that the launcher writes to the merge stamp, below the input hash."""
    with stamp.open("a", encoding="utf-8") as lines:
        lines.write(json.dumps(_levels(merged), sort_keys=True) + "\n")


def _last_written(stamp: Path) -> dict[str, str]:
    try:
        lines = stamp.read_text(encoding="utf-8").splitlines()
        known = json.loads(lines[1])
    except OSError, ValueError, IndexError:
        # No stamp, or one from before it held trust: every entry the inputs lack is Codex's.
        return {}
    return known if isinstance(known, dict) else {}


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
    # The launcher installs config.toml before the stamp. Reading them the other way round
    # keeps a concurrent launch from making trust that an input just revoked look like Codex's.
    known = _last_written(home / "config.merge.sha256")
    try:
        saved = _levels(tomllib.loads((home / "config.toml").read_text(encoding="utf-8")))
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
