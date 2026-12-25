# Copyright (c) 2026 Bad3r
"""Compare desktop-managed browser plugins with the active Home Manager generation."""

import json
import os
import sys
import tomllib
from pathlib import Path
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from typing import Any


def _read(path: Path) -> dict[str, Any]:
    if not path.is_file():
        raise FileNotFoundError(path)
    return json.loads(path.read_bytes())


def _check(base: Path, wrapper: Path) -> list[str]:
    config = tomllib.loads(base.read_text())
    node = config["mcp_servers"]["node_repl"]
    env = node["env"]
    home = Path(env["CODEX_HOME"])
    cache = home / "plugins/cache/openai-bundled"
    market = Path(config["marketplaces"]["openai-bundled"]["source"])
    resources = Path(node["command"]).parents[2]
    bundled = resources / "plugins/openai-bundled/plugins"
    enabled = {
        key.removesuffix("@openai-bundled")
        for key, plugin in config["plugins"].items()
        if key.endswith("@openai-bundled") and plugin["enabled"]
    }
    if not enabled.intersection({"browser", "chrome", "unified-computer-use"}):
        return []

    errors = []
    key = _read(market / ".materialization-key")
    if key["appVersion"] != env["BROWSER_USE_CODEX_APP_VERSION"]:
        errors.append(f"Marketplace needs ChatGPT {env['BROWSER_USE_CODEX_APP_VERSION']}")
    versions = {p["name"]: p["version"] for p in key["plugins"]}
    manifest = Path(".codex-plugin/plugin.json")
    for name in sorted(enabled):
        # Some bundled plugins release independently of ChatGPT.
        version = _read(bundled / name / manifest)["version"]
        root = cache / name
        installed = root / version
        if versions.get(name) != version:
            errors.append(f"Marketplace needs {name} {version}")
        # Codex ignores symlinks and can prefer a leftover version after rollback.
        if not root.is_dir() or {
            p.name for p in root.iterdir() if p.is_dir(follow_symlinks=False)
        } != {version}:
            errors.append(f"Expected only {name} {version} in {root}")
            continue
        metadata = _read(installed / manifest)
        if metadata["name"] != name or metadata["version"] != version:
            errors.append(f"Incorrect manifest in {installed}")
        errors.extend(_check_plugin(installed, node, wrapper))
    return errors


def _check_plugin(installed: Path, node: dict[str, Any], wrapper: Path) -> list[str]:
    name = installed.parent.name
    env = node["env"]
    if name == "chrome":
        latest = installed.parent / "latest"
        if (
            not latest.is_symlink()
            or not latest.is_dir()
            or latest.resolve() != installed.resolve()
        ):
            return [f"{latest} must link to {installed}"]
    if name == "browser":
        service = Path(json.loads(env["NODE_REPL_TRUSTED_SERVICES"])["browser"])
        if service != installed / "scripts/browser-service.mjs" or not service.is_file():
            return [f"Missing or stale browser service {service}"]
    if name != "unified-computer-use":
        return []

    cua = _read(installed / ".mcp.json")["mcpServers"]["cua_repl"]
    cached = cua["env"]
    errors = []
    surfaces = cached["CUA_REPL_ENABLED_SURFACES"].split(",")
    if cua["enabled"] is not True or "browser" not in surfaces:
        errors.append("cua_repl browser automation is disabled")
    if cua["command"] != node["command"]:
        errors.append("cua_repl command differs from the active node_repl")
    keys = (
        "NODE_REPL_NODE_PATH",
        "NODE_REPL_NODE_MODULE_DIRS",
        "NODE_REPL_TRUSTED_CODE_PATHS",
        "BROWSER_USE_CODEX_APP_VERSION",
        "CODEX_HOME",
    )
    errors.extend(f"cua_repl has a stale {key}" for key in keys if cached[key] != env[key])
    errors.extend(
        f"Unavailable executable {path}"
        for path in (node["command"], env["NODE_REPL_NODE_PATH"], wrapper)
        if not Path(path).is_file() or not os.access(path, os.X_OK)
    )
    errors.extend(
        f"CODEX_CLI_PATH {path} does not select {wrapper}"
        for path in {env["CODEX_CLI_PATH"], cached["CODEX_CLI_PATH"]}
        if not Path(path).is_absolute()
        or not Path(path).is_file()
        or Path(path).resolve() != wrapper.resolve()
    )
    modules = Path(env["NODE_REPL_NODE_MODULE_DIRS"])
    if not modules.is_dir():
        errors.append(f"Missing Node module directory {modules}")
    # The unified runtime loads the package export separately from the cached service.
    service = json.loads(cached["NODE_REPL_TRUSTED_SERVICES"])["browser"]
    if (
        service != "@oai/browser-desktop/service"
        or not (modules / "@oai/browser-desktop/scripts/browser-service.mjs").is_file()
    ):
        errors.append("Missing or stale cua_repl browser service")
    return errors


if __name__ == "__main__":
    try:
        issues = _check(Path(sys.argv[1]), Path(sys.argv[2]))
    except (OSError, KeyError, ValueError, TypeError, AttributeError, RecursionError) as exc:
        sys.exit(f"Codex browser cache could not be read ({exc})")
    if issues:
        sys.exit("\n".join(f"Codex browser cache: {issue}" for issue in issues))
