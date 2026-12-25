# Copyright (c) 2026 Bad3r
"""Merge the Codex configuration layers for launch and activation."""

import tomllib
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from pathlib import Path
    from typing import Any


def _read(label: str, path: Path, *, optional: bool = False) -> dict[str, Any]:
    try:
        return tomllib.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError as exc:
        if optional:
            return {}
        msg = f"{label}: missing {path}"
        raise SystemExit(msg) from exc
    except OSError as exc:
        msg = f"{label}: failed to read {path}: {exc}"
        raise SystemExit(msg) from exc
    except tomllib.TOMLDecodeError as exc:
        msg = f"{label}: invalid TOML in {path}: {exc}"
        raise SystemExit(msg) from exc


def _merge(base: dict[str, Any], override: dict[str, Any]) -> None:
    for key, value in override.items():
        current = base.get(key)
        if isinstance(current, dict) and isinstance(value, dict):
            _merge(current, value)
        else:
            base[key] = value


def merged_config(base: Path, home: Path) -> dict[str, Any]:
    """Apply mutable preferences within the desktop providers available on this host."""
    merged = _read("base config", base)
    # The host registers both marketplaces together, independently of plugin preferences.
    desktop = "openai-bundled" in merged.get("marketplaces", {})
    for label, name in (
        ("nix-managed projects", "projects.nix.toml"),
        ("user-managed projects", "trusted-projects.toml"),
        ("user overrides", "overrides.toml"),
    ):
        _merge(merged, _read(label, home / name, optional=True))

    if not desktop:
        markets = {"openai-bundled", "openai-primary-runtime"}
        for market in markets:
            merged.get("marketplaces", {}).pop(market, None)
        plugins = merged.get("plugins", {})
        for key in list(plugins):
            if key.rpartition("@")[2] in markets:
                del plugins[key]
        merged.get("mcp_servers", {}).pop("node_repl", None)
    return merged
