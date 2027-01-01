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


def _tables(config: dict[str, Any]) -> dict[str, dict[str, Any]]:
    return {name: config[name] for name in TABLES if isinstance(config.get(name), dict)}


def keep_saved(home: Path, merged: dict[str, Any]) -> str:
    """Add Codex's saved choices to ``merged``; return the comment that records the inputs' keys.

    A key of a table is kept or replaced whole. Codex exits at startup when a saved
    shortcut shares its key with one from an input, or when half a preset is left.
    """
    inputs = {name: sorted(table) for name, table in _tables(merged).items()}
    try:
        text = (home / "config.toml").read_text(encoding="utf-8")
        known = recorded(text, SETTINGS)
        # Without a record, settings that an input has since dropped would look like Codex's.
        if known is not None:
            for name, table in _tables(tomllib.loads(text)).items():
                managed = {*known.get(name, ()), *inputs.get(name, ())}
                added = {key: value for key, value in table.items() if key not in managed}
                # An input can hold something other than a table here, and it wins.
                if added and isinstance(merged.setdefault(name, {}), dict):
                    merged[name].update(added)
    except FileNotFoundError:
        pass
    except (OSError, ValueError) as exc:
        print(f"codex-wrapper: WARNING: no saved choices kept: {exc}", file=sys.stderr)
    return comment(SETTINGS, inputs)
