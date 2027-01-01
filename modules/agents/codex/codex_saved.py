# Copyright (c) 2026 Bad3r
"""Keep the choices Codex saves to its generated config.toml, such as dismissed notices.

The launcher rebuilds config.toml when an input changes. Each rebuild carries over
what Codex added to the tables below and records which keys came from the inputs, so
the next one can tell the two apart. A key that an input sets keeps the input's value.
"""

import sys
import tomllib
from typing import TYPE_CHECKING

from codex_trust import comment, recorded

if TYPE_CHECKING:
    from pathlib import Path
    from typing import Any

SETTINGS = "# codex-wrapper settings: "
# Preferences and answers to prompts; in hooks, trust tied to each hook's hash. Tables
# that set permissions or define servers and plugins stay out: Nix owns them, and a
# partial entry can stop Codex from starting.
TABLES = ("desktop", "hooks", "notice", "tool_suggest", "tui")


def _keys(table: dict[str, Any]) -> dict[str, Any]:
    return {key: _keys(item) if isinstance(item, dict) else True for key, item in table.items()}


def _added(saved: dict[str, Any], known: dict[str, Any]) -> dict[str, Any]:
    added = {}
    for key, value in saved.items():
        if key not in known:
            added[key] = value
        elif isinstance(value, dict) and isinstance(known[key], dict):
            nested = _added(value, known[key])
            if nested:
                added[key] = nested
    return added


def _fill(merged: dict[str, Any], saved: dict[str, Any]) -> None:
    for key, value in saved.items():
        if key not in merged:
            merged[key] = value
        elif isinstance(value, dict) and isinstance(merged[key], dict):
            _fill(merged[key], value)


def keep_saved(home: Path, merged: dict[str, Any]) -> str:
    """Add Codex's saved choices to ``merged``; return the comment that records the inputs' keys."""
    inputs = _keys({table: merged[table] for table in TABLES if table in merged})
    try:
        text = (home / "config.toml").read_text(encoding="utf-8")
        known = recorded(text, SETTINGS)
        # Without a record, settings that an input has since dropped would look like Codex's.
        if known is not None:
            config = tomllib.loads(text)
            saved = {table: config[table] for table in TABLES if table in config}
            added = _added(saved, known)
            # Codex exits at startup when two actions share a key, so never mix its
            # saved shortcuts with those of an input.
            tui = merged.get("tui")
            if isinstance(tui, dict) and "keymap" in tui:
                added.get("tui", {}).pop("keymap", None)
            _fill(merged, added)
    except FileNotFoundError:
        pass
    except (OSError, ValueError) as exc:
        print(f"codex-wrapper: WARNING: no saved choices kept: {exc}", file=sys.stderr)
    return comment(SETTINGS, inputs)
