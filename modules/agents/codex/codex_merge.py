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
    except UnicodeDecodeError as exc:
        msg = f"{label}: invalid UTF-8 in {path}: {exc}"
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


def _check_tables(label: str, path: Path, data: dict[str, Any]) -> dict[str, Any]:
    for key in ("marketplaces", "plugins", "mcp_servers"):
        if key in data and not isinstance(data[key], dict):
            msg = f"{label}: {key} must be a table in {path}"
            raise SystemExit(msg)
    return data


def merged_config(base: Path, home: Path) -> dict[str, Any]:
    """Apply mutable preferences within the desktop providers available on this host."""
    merged = _check_tables("base config", base, _read("base config", base))
    base_markets = merged.get("marketplaces")
    # The host registers both marketplaces together, independently of plugin preferences.
    desktop = isinstance(base_markets, dict) and "openai-bundled" in base_markets
    for label, name in (
        ("nix-managed projects", "projects.nix.toml"),
        ("user-managed projects", "trusted-projects.toml"),
        ("user overrides", "overrides.toml"),
    ):
        path = home / name
        _merge(merged, _check_tables(label, path, _read(label, path, optional=True)))

    if not desktop:
        markets = {"openai-bundled", "openai-primary-runtime"}
        marketplaces = merged.get("marketplaces")
        if isinstance(marketplaces, dict):
            for market in markets:
                marketplaces.pop(market, None)
        plugins = merged.get("plugins")
        if isinstance(plugins, dict):
            for key in list(plugins):
                _, sep, market = key.rpartition("@")
                if sep == "@" and market in markets:
                    del plugins[key]
        mcp_servers = merged.get("mcp_servers")
        if isinstance(mcp_servers, dict):
            mcp_servers.pop("node_repl", None)
    return merged
