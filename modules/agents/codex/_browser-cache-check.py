# Copyright (c) 2026 Bad3r
"""Exercise cache drift against the generated config with a disposable desktop bundle."""

import json
import subprocess
import sys
import tomllib
from pathlib import Path

root = Path.cwd()
base = root / "config.base.toml"
text = Path("@generated@").read_text()
original = tomllib.loads(text)["mcp_servers"]["node_repl"]
resources = root / "resources"
home = root / "home"
profile = root / "profile/codex"
wrapper = root / "wrapper"
base.write_text(
    text.replace(str(Path(original["command"]).parents[2]), str(resources))
    .replace(original["env"]["CODEX_HOME"], str(home))
    .replace(original["env"]["CODEX_CLI_PATH"], str(profile))
)
config = tomllib.loads(base.read_text())
node = config["mcp_servers"]["node_repl"]
env = node["env"]
version = env["BROWSER_USE_CODEX_APP_VERSION"]
cache = home / "plugins/cache/openai-bundled"
market = Path(config["marketplaces"]["openai-bundled"]["source"])
stamp = market / ".materialization-key"
service = Path(json.loads(env["NODE_REPL_TRUSTED_SERVICES"])["browser"])
modules = Path(env["NODE_REPL_NODE_MODULE_DIRS"])
latest = cache / "chrome/latest"
mcp = cache / "unified-computer-use" / version / ".mcp.json"


def check(error: str = "") -> None:
    result = subprocess.run(
        [sys.executable, "-I", "@checker@"],
        capture_output=True,
        text=True,
        timeout=10,
        check=False,
    )
    if (
        result.returncode != int(bool(error))
        or error not in result.stderr
        or "Traceback" in result.stderr
    ):
        raise AssertionError((error, result))


check(".materialization-key")
for executable in (wrapper, Path(node["command"]), Path(env["NODE_REPL_NODE_PATH"])):
    executable.parent.mkdir(parents=True, exist_ok=True)
    executable.touch(mode=0o700)
profile.parent.mkdir()
profile.symlink_to(wrapper)
for path in (service, modules / "@oai/browser-desktop/scripts/browser-service.mjs"):
    path.parent.mkdir(parents=True)
    path.touch()

plugins = []
for name in ("browser", "chrome", "unified-computer-use", "codex-app-tools", "plan", "visualize"):
    release = "2.3.4" if name in {"plan", "visualize"} else version
    metadata = {"name": name, "version": release}
    plugins.append(metadata)
    for directory in (resources / "plugins/openai-bundled/plugins" / name, cache / name / release):
        manifest = directory / ".codex-plugin/plugin.json"
        manifest.parent.mkdir(parents=True)
        manifest.write_text(json.dumps(metadata))
latest.symlink_to(version)
market.mkdir(parents=True)
stamp.write_text(json.dumps({"appVersion": version, "plugins": plugins}))
runtime = {
    "enabled": True,
    "command": node["command"],
    "env": {
        **env,
        "CUA_REPL_ENABLED_SURFACES": "browser",
        "NODE_REPL_TRUSTED_SERVICES": json.dumps({"browser": "@oai/browser-desktop/service"}),
    },
}
valid = json.dumps({"mcpServers": {"cua_repl": runtime}})
mcp.write_text(valid)
check()


def check_drift(field: str, *, value: str | bool, error: str) -> None:
    broken = json.loads(valid)
    server = broken["mcpServers"]["cua_repl"]
    target = server if field in {"command", "enabled"} else server["env"]
    target[field] = value
    mcp.write_text(json.dumps(broken))
    check(error)


previous = root / "previous-build"
previous.touch(mode=0o700)
for field in (
    "command",
    "NODE_REPL_NODE_PATH",
    "NODE_REPL_NODE_MODULE_DIRS",
    "NODE_REPL_TRUSTED_CODE_PATHS",
    "BROWSER_USE_CODEX_APP_VERSION",
    "CODEX_HOME",
    "CODEX_CLI_PATH",
):
    check_drift(field, value=str(previous), error=field)
check_drift("enabled", value=False, error="browser automation is disabled")
check_drift("CUA_REPL_ENABLED_SURFACES", value="computer", error="browser automation is disabled")
check_drift(
    "NODE_REPL_TRUSTED_SERVICES",
    value=json.dumps({"browser": "wrong"}),
    error="stale cua_repl browser service",
)
mcp.write_text("{")
check("could not be read")
mcp.write_text(valid)
latest.unlink()
latest.symlink_to(root)
check("must link")
latest.unlink()
latest.symlink_to(version)
manifest = cache / "visualize/2.3.4/.codex-plugin/plugin.json"
original_manifest = manifest.read_bytes()
manifest.write_text(json.dumps({"name": "visualize", "version": "old"}))
check("Incorrect manifest")
manifest.write_bytes(original_manifest)
for path, error in ((latest, "must link"), (service, "browser service"), (wrapper, "executable")):
    saved = path.rename(path.with_suffix(".saved"))
    check(error)
    saved.rename(path)
shadow = cache / "browser/local"
shadow.mkdir()
check("Expected only browser")
overrides = home / "overrides.toml"
browser = '[plugins."browser@openai-bundled"]\nenabled = '
overrides.write_text(browser + "false\n")
check()
defaults = base.read_text()
base.write_text(defaults.replace(browser + "true", browser + "false"))
overrides.write_text("")
check()
overrides.write_text(browser + "true\n")
check("Expected only browser")
base.write_text(defaults)
overrides.write_text(browser + '"false"\n')
check("Expected a boolean")
overrides.write_text(browser + "[")
check("overrides.toml")
overrides.write_text("""
[plugins."../unknown@openai-bundled"]
enabled = true
[mcp_servers.node_repl.env]
CODEX_HOME = "/wrong"
""")
shadow.rmdir()
stamp.write_text(json.dumps({"appVersion": "old", "plugins": plugins}))
check("Marketplace needs ChatGPT")
stamp.write_text(json.dumps({"appVersion": version, "plugins": plugins}))
check()
print("Browser cache checks detected drift and accepted the restored bundle.")
