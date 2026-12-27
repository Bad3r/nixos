# Copyright (c) 2026 Bad3r

import copy
import json
import os
import subprocess
import tomllib
from pathlib import Path
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from typing import Any

executable = "@executable@"
wrapper = "@wrapper@"
cli_base = Path("@cliBase@")


def launch(directory: Path) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [wrapper, "--strict-config", "app-server", "--stdio"],
        env=dict(os.environ, CODEX_HOME=str(directory)),
        input="",
        capture_output=True,
        text=True,
        timeout=30,
        check=False,
    )


def exit_report(result: subprocess.CompletedProcess[str]) -> str:
    """Name the exit status; a launch that a signal ends can leave stderr empty."""
    return f"exit status {result.returncode}: {result.stderr}"


def read_config(path: Path) -> dict[str, Any]:
    return tomllib.loads(path.read_text())


def require(*, condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


generated = Path.cwd() / "generated"
result = launch(generated)
require(condition=result.returncode == 0, message=exit_report(result))
config = read_config(generated / "config.toml")
require(
    condition=config["features"]["secret_auth_storage"] is False,
    message="The generated config must select the direct keyring backend",
)
features = subprocess.run(
    [executable, "features", "list"],
    env=dict(os.environ, CODEX_HOME=str(generated)),
    capture_output=True,
    text=True,
    check=True,
    timeout=30,
)
for line in features.stdout.splitlines():
    name, *stage, enabled = line.split()
    if name in config.get("features", {}):
        require(condition=" ".join(stage) != "removed", message=line)
print("Generated configuration accepted; no configured feature is marked removed.")


def check_desktop_switch() -> None:
    home = Path.cwd() / "switch"
    home.mkdir()
    base = home / "config.base.toml"
    desktop_base = generated / "config.base.toml"
    desktop = read_config(desktop_base)
    markets = {"openai-bundled", "openai-primary-runtime"}
    require(
        condition="claude-plugins-official" not in config.get("marketplaces", {})
        and not any(key.endswith("@claude-plugins-official") for key in config["plugins"]),
        message="The Codex config must omit the Claude Code marketplace and its plugins",
    )
    require(
        condition=desktop["plugins"]["unified-computer-use@openai-bundled"]["enabled"]
        and desktop["plugins"]["documents@openai-primary-runtime"]["enabled"],
        message="Both desktop marketplaces must supply enabled plugins",
    )
    cli = copy.deepcopy(desktop)
    for key in desktop["plugins"]:
        if key.split("@")[-1] in markets:
            del cli["plugins"][key]
    for market in markets:
        del cli["marketplaces"][market]
    del cli["mcp_servers"]["node_repl"]

    require(condition=read_config(cli_base) == cli, message="unexpected CLI-only base config")

    def switch() -> None:
        for source, wanted in ((desktop_base, desktop), (cli_base, cli), (desktop_base, desktop)):
            base.write_bytes(source.read_bytes())
            result = launch(home)
            require(condition=result.returncode == 0, message=exit_report(result))
            actual = read_config(home / "config.toml")
            for key in actual.keys() | wanted.keys():
                require(
                    condition=actual.get(key) == wanted.get(key),
                    message=f"{source}: unexpected {key}",
                )

    switch()
    # A previous desktop generation can leave explicit registrations in mutable layers.
    overrides = home / "overrides.toml"
    saved = b"""[plugins."unified-computer-use@openai-bundled"]
enabled = true
[plugins."documents@openai-primary-runtime"]
enabled = true
[plugins."chrome@openai-bundled"]
enabled = false
[plugins."codex-security@openai-curated-remote"]
enabled = false
[marketplaces.openai-bundled]
source_type = "local"
source = "/previous/bundle"
[marketplaces.openai-primary-runtime]
source_type = "local"
source = "/previous/runtime"
[mcp_servers.node_repl]
command = "/previous/node_repl"
"""
    overrides.write_bytes(saved)
    for mode in (desktop, cli):
        mode["plugins"]["codex-security@openai-curated-remote"]["enabled"] = False
    desktop["plugins"]["chrome@openai-bundled"]["enabled"] = False
    desktop["marketplaces"]["openai-bundled"]["source"] = "/previous/bundle"
    desktop["marketplaces"]["openai-primary-runtime"]["source"] = "/previous/runtime"
    desktop["mcp_servers"]["node_repl"]["command"] = "/previous/node_repl"
    switch()
    require(condition=overrides.read_bytes() == saved, message="edited user preferences")
    print("Desktop removal and restoration preserve independent CLI settings.")


check_desktop_switch()


def check_auth_backend(originator: str, *, expected_secret: bool, explicit: bool = False) -> None:
    host = ["-c", "features.code_mode_host=true"]
    args = [
        *host,
        "app-server",
        "--analytics-default-enabled",
        *(["-c", "features.secret_auth_storage=true"] if explicit else []),
        "-c",
        "features.shell_snapshot=false",
    ]
    env = dict(os.environ, CODEX_HOME=str(auth), CODEX_INTERNAL_ORIGINATOR_OVERRIDE=originator)
    with subprocess.Popen(
        ["timeout", "30", wrapper, *args],
        env=env,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        text=True,
    ) as server:
        # Closing stdin before the reply can cancel config/read during shutdown.
        server.stdin.write(
            '{"id":1,"method":"initialize","params":{"clientInfo":{"name":"test","version":"1"}}}\n'
            '{"method":"initialized"}\n'
            '{"id":"read","method":"config/read","params":{}}\n'
        )
        server.stdin.flush()
        reply = next((r for r in map(json.loads, server.stdout) if r.get("id") == "read"), {})
        server.stdin.close()
        status = server.wait()
        require(
            condition=status == 0 and "result" in reply,
            message=f"{originator}: exit status {status}: {reply}",
        )
    flags = reply["result"]["config"]["features"]
    expected_flags = {
        "secret_auth_storage": expected_secret,
        "code_mode_host": True,
        "shell_snapshot": False,
    }
    for key, value in expected_flags.items():
        require(
            condition=flags.get(key) is value,
            message=f"{originator}: expected {key}={value}, got {flags.get(key)}",
        )


auth = Path.cwd() / "auth"
auth.mkdir()
(auth / "config.base.toml").write_text("""cli_auth_credentials_store = "ephemeral"
[analytics]
enabled = false
[features]
secret_auth_storage = false
code_mode_host = false
shell_snapshot = true
""")
check_auth_backend("codex_cli_rs", expected_secret=False)
check_auth_backend("Codex Desktop", expected_secret=False)
check_auth_backend("Codex Desktop", expected_secret=True, explicit=True)
(auth / "overrides.toml").write_text("[features]\nsecret_auth_storage = true\n")
check_auth_backend("Codex Desktop", expected_secret=True)
check_auth_backend("codex_cli_rs", expected_secret=True)
print("Desktop follows the merged auth backend and preserves unrelated CLI overrides.")

fixture = Path.cwd() / "merge"
fixture.mkdir()
base = fixture / "config.base.toml"
managed = fixture / "projects.nix.toml"
projects = fixture / "trusted-projects.toml"
overrides = fixture / "overrides.toml"
output = fixture / "config.toml"
stamp = fixture / "config.merge.sha256"
base.write_text("""model_verbosity = "low"
approvals_reviewer = "user"
[approval_policy.granular]
sandbox_approval = true
rules = true
mcp_elicitations = true
request_permissions = true
skill_approval = true
[projects."/fixture/base"]
trust_level = "trusted"
[projects."/fixture/shared"]
trust_level = "trusted"
""")
expected = read_config(base)


def expect_merge(label: str) -> None:
    result = launch(fixture)
    require(condition=result.returncode == 0, message=f"{label}: {exit_report(result)}")
    actual = read_config(output)
    require(condition=actual == expected, message=f"{label}: expected {expected!r}, got {actual!r}")


expect_merge("base with optional inputs absent")
managed.write_text("""[projects."/fixture/managed"]
trust_level = "trusted"
[projects."/fixture/shared"]
trust_level = "untrusted"
""")
expected["projects"].update(read_config(managed)["projects"])
expect_merge("managed project layer overrides base")

projects.write_text("""[projects."/fixture/user"]
trust_level = "trusted"
[projects."/fixture/shared"]
trust_level = "trusted"
""")
expected["projects"].update(read_config(projects)["projects"])
expect_merge("mutable project layer overrides managed projects")

overrides.write_text("""approval_policy = "never"
approvals_reviewer = "auto_review"
[projects."/fixture/shared"]
trust_level = "untrusted"
""")
expected["approval_policy"] = "never"
expected["approvals_reviewer"] = "auto_review"
expected["projects"].update(read_config(overrides)["projects"])
expect_merge("settings overrides win and replace a policy table with a scalar")

base.write_text(base.read_text().replace('model_verbosity = "low"', 'model_verbosity = "high"'))
expected["model_verbosity"] = "high"
expect_merge("base change invalidates cache and preserves overrides")

managed.write_text(
    managed.read_text() + '\n[projects."/fixture/managed-added"]\ntrust_level = "trusted"\n'
)
expected["projects"]["/fixture/managed-added"] = {"trust_level": "trusted"}
expect_merge("managed project change invalidates cache and preserves overrides")

projects.write_text(
    projects.read_text() + '\n[projects."/fixture/user-added"]\ntrust_level = "trusted"\n'
)
expected["projects"]["/fixture/user-added"] = {"trust_level": "trusted"}
expect_merge("mutable project change invalidates cache and preserves overrides")

overrides.write_text("[approval_policy.granular]\nrules = false\n")
expected["approval_policy"] = copy.deepcopy(read_config(base)["approval_policy"])
expected["approval_policy"]["granular"]["rules"] = False
expected["approvals_reviewer"] = read_config(base)["approvals_reviewer"]
expected["projects"]["/fixture/shared"] = read_config(projects)["projects"]["/fixture/shared"]
expect_merge("partial granular override preserves siblings and removes old override keys")

for path, label in ((projects, "user-managed projects"), (overrides, "user overrides")):
    original = path.read_text()
    previous_output = output.read_bytes()
    previous_stamp = stamp.read_bytes()
    path.write_text("[\n")
    try:
        result = launch(fixture)
        require(condition=result.returncode != 0, message=f"accepted malformed {label}")
        require(condition=label in result.stderr, message=f"{label}: {exit_report(result)}")
        require(
            condition=output.read_bytes() == previous_output,
            message=f"malformed {label} replaced valid config",
        )
        require(
            condition=stamp.read_bytes() == previous_stamp,
            message=f"malformed {label} advanced cache stamp",
        )
    finally:
        path.write_text(original)
    expect_merge(f"recovery after malformed {label}")

overrides.unlink()
expected["approval_policy"] = read_config(base)["approval_policy"]
expect_merge("removing overrides restores the managed policy")

projects.unlink()
expected["projects"] = read_config(base)["projects"] | read_config(managed)["projects"]
expect_merge("removing mutable projects removes their entries and restores managed precedence")
print("Configuration layer precedence, regeneration, overrides, and failure recovery passed.")


def check_merge_edge_cases() -> None:
    bad_utf8 = Path.cwd() / "merge-utf8"
    bad_utf8.mkdir()
    (bad_utf8 / "config.base.toml").write_bytes(cli_base.read_bytes())
    ok_result = launch(bad_utf8)
    require(condition=ok_result.returncode == 0, message=exit_report(ok_result))
    out = bad_utf8 / "config.toml"
    st = bad_utf8 / "config.merge.sha256"
    prev_out = out.read_bytes()
    prev_st = st.read_bytes()
    (bad_utf8 / "overrides.toml").write_bytes(b"\xff\xfe\n")
    utf8_result = launch(bad_utf8)
    require(condition=utf8_result.returncode != 0, message="accepted invalid UTF-8 overrides.toml")
    require(
        condition="user overrides" in utf8_result.stderr and "Traceback" not in utf8_result.stderr,
        message=f"unexpected UTF-8 failure: {exit_report(utf8_result)}",
    )
    require(
        condition=out.read_bytes() == prev_out and st.read_bytes() == prev_st,
        message="invalid UTF-8 overrides.toml changed valid config or stamp",
    )

    non_table = Path.cwd() / "merge-non-table"
    non_table.mkdir()
    (non_table / "config.base.toml").write_bytes(cli_base.read_bytes())
    ok_result = launch(non_table)
    require(condition=ok_result.returncode == 0, message=exit_report(ok_result))
    nt_out = non_table / "config.toml"
    nt_st = non_table / "config.merge.sha256"
    nt_prev_out = nt_out.read_bytes()
    nt_prev_st = nt_st.read_bytes()
    nt_overrides = non_table / "overrides.toml"
    for key in ("marketplaces", "plugins", "mcp_servers"):
        nt_overrides.write_text(f"{key} = false\n")
        nt_result = launch(non_table)
        require(
            condition=nt_result.returncode != 0,
            message=f"accepted non-table {key} override",
        )
        require(
            condition=(
                "user overrides" in nt_result.stderr
                and f"{key} must be a table" in nt_result.stderr
                and str(nt_overrides) in nt_result.stderr
                and "Traceback" not in nt_result.stderr
            ),
            message=f"unexpected non-table {key} failure: {exit_report(nt_result)}",
        )
        require(
            condition=nt_out.read_bytes() == nt_prev_out and nt_st.read_bytes() == nt_prev_st,
            message=f"non-table {key} override changed valid config or stamp",
        )

    bare_key = Path.cwd() / "merge-bare-key"
    bare_key.mkdir()
    (bare_key / "config.base.toml").write_bytes(cli_base.read_bytes())
    (bare_key / "overrides.toml").write_text("[plugins.openai-bundled]\nenabled = false\n")
    bk_result = launch(bare_key)
    require(
        condition="Traceback" not in bk_result.stderr,
        message=f"bare plugin key crashed merge: {exit_report(bk_result)}",
    )
    merged_plugins = read_config(bare_key / "config.toml").get("plugins", {})
    require(
        condition=merged_plugins.get("openai-bundled") == {"enabled": False},
        message=f"bare plugin key openai-bundled was stripped: {merged_plugins!r}",
    )
    print("Config merge handled invalid UTF-8, non-table overrides, and bare plugin keys.")


check_merge_edge_cases()
