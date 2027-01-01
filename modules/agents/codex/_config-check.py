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
    path.write_text("[\n")
    try:
        result = launch(fixture)
        require(condition=result.returncode != 0, message=f"accepted malformed {label}")
        require(condition=label in result.stderr, message=f"{label}: {exit_report(result)}")
        require(
            condition=output.read_bytes() == previous_output,
            message=f"malformed {label} replaced valid config",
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
    prev_out = out.read_bytes()
    (bad_utf8 / "overrides.toml").write_bytes(b"\xff\xfe\n")
    utf8_result = launch(bad_utf8)
    require(condition=utf8_result.returncode != 0, message="accepted invalid UTF-8 overrides.toml")
    require(
        condition="user overrides" in utf8_result.stderr and "Traceback" not in utf8_result.stderr,
        message=f"unexpected UTF-8 failure: {exit_report(utf8_result)}",
    )
    require(
        condition=out.read_bytes() == prev_out,
        message="invalid UTF-8 overrides.toml changed valid config",
    )

    non_table = Path.cwd() / "merge-non-table"
    non_table.mkdir()
    (non_table / "config.base.toml").write_bytes(cli_base.read_bytes())
    ok_result = launch(non_table)
    require(condition=ok_result.returncode == 0, message=exit_report(ok_result))
    nt_out = non_table / "config.toml"
    nt_prev_out = nt_out.read_bytes()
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
            condition=nt_out.read_bytes() == nt_prev_out,
            message=f"non-table {key} override changed valid config",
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


TRUST_SEED = '# Mutable project trust.\n#\n# [projects."/path/to/project"]\n'


class TrustHome:
    """A Codex home whose launcher rebuilds config.toml on each switch."""

    def __init__(self, name: str) -> None:
        self.home = Path.cwd() / name
        self.home.mkdir()
        self.managed = self.home / "projects.nix.toml"
        self.user = self.home / "trusted-projects.toml"
        self.out = self.home / "config.toml"
        self.generation = 0
        self.managed.write_text('[projects."/fixture/managed"]\ntrust_level = "trusted"\n')
        self.user.write_text(TRUST_SEED)

    def levels(self) -> dict[str, str]:
        projects = read_config(self.out).get("projects", {})
        return {path: entry["trust_level"] for path, entry in projects.items()}

    def codex_saves(self, path: str, level: str) -> None:
        """Set the trust level the way Codex does, as a table of its own."""
        header = f'[projects."{path}"]\n'
        before, _, after = self.out.read_text().partition(header)
        after = after.partition("\n")[2]
        self.out.write_text(f'{before}\n{header}trust_level = "{level}"\n{after}')

    def switch(self, label: str, wanted: dict[str, str]) -> None:
        self.generation += 1
        base = self.home / "config.base.toml"
        base.write_text(f"project_doc_max_bytes = {self.generation}\n")
        result = launch(self.home)
        require(condition=result.returncode == 0, message=f"{label}: {exit_report(result)}")
        actual = self.levels()
        require(condition=actual == wanted, message=f"{label}: {actual!r} is not {wanted!r}")


def start_thread(home: Path, folder: Path) -> None:
    """Start a thread that may write to the folder, for which Codex saves trust."""
    requests = (
        {
            "id": 1,
            "method": "initialize",
            "params": {"clientInfo": {"name": "test", "version": "1"}},
        },
        {"method": "initialized"},
        {
            "id": "start",
            "method": "thread/start",
            "params": {"cwd": str(folder), "sandbox": "workspace-write"},
        },
    )
    with subprocess.Popen(
        ["timeout", "30", wrapper, "app-server", "--stdio"],
        env=dict(os.environ, CODEX_HOME=str(home)),
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        text=True,
    ) as server:
        server.stdin.write("".join(json.dumps(request) + "\n" for request in requests))
        server.stdin.flush()
        reply = next((r for r in map(json.loads, server.stdout) if r.get("id") == "start"), {})
        server.stdin.close()
    require(condition="result" in reply, message=f"thread/start: {reply}")


def check_saved_trust() -> None:
    trust = TrustHome("trust")
    # A file from before it recorded trust: the first launch must keep what Codex saved.
    trust.out.write_text('[projects."/fixture/old"]\ntrust_level = "trusted"\n')
    wanted = {"/fixture/managed": "trusted", "/fixture/old": "trusted"}
    trust.switch("trust saved before the upgrade", wanted)
    require(
        condition=trust.user.read_text().startswith(TRUST_SEED),
        message="lost the user's comments",
    )

    folder = Path.cwd() / "new-project"
    # Codex saves no trust for a folder without a project marker.
    (folder / ".git").mkdir(parents=True)
    (folder / ".git/HEAD").write_text("ref: refs/heads/main\n")
    records = [line for line in trust.out.read_text().splitlines() if line.startswith("# codex")]
    start_thread(trust.home, folder)
    kept = [line for line in trust.out.read_text().splitlines() if line.startswith("# codex")]
    require(condition=bool(kept) and kept == records, message=f"Codex changed {records!r}")
    wanted[str(folder)] = "trusted"
    require(
        condition=trust.levels() == wanted,
        message=f"Codex saved {trust.levels()!r}, not {wanted!r}",
    )
    trust.switch("trust that Codex saved", wanted)

    trust.codex_saves("/fixture/declined", "untrusted")
    trust.codex_saves("/fixture/managed", "untrusted")
    wanted |= {"/fixture/declined": "untrusted", "/fixture/managed": "untrusted"}
    trust.switch("declined folders", wanted)
    trust.codex_saves("/fixture/declined", "trusted")
    wanted["/fixture/declined"] = "trusted"
    trust.switch("a changed answer", wanted)
    before = trust.user.read_bytes()
    trust.switch("a switch without new trust", wanted)
    require(condition=trust.user.read_bytes() == before, message="rewrote unchanged trust")
    print("Project trust that Codex saved survives a switch.")


def check_edited_trust() -> None:
    trust = TrustHome("trust-edits")
    trust.switch("first launch", {"/fixture/managed": "trusted"})
    trust.codex_saves("/fixture/saved", "trusted")
    trust.switch("saved", {"/fixture/managed": "trusted", "/fixture/saved": "trusted"})

    # Trust that the launcher wrote from an input goes away with the input.
    trust.user.write_text(TRUST_SEED)
    trust.managed.unlink()
    trust.switch("revoked trust", {})

    # An edit to the user's file wins over what Codex saved before it.
    trust.codex_saves("/fixture/conflict", "trusted")
    trust.user.write_text('[projects]\n"/fixture/conflict" = { trust_level = "untrusted" }\n')
    trust.switch("conflicting edit", {"/fixture/conflict": "untrusted"})

    # A linked file stays a link, and an inline table stays valid.
    linked = trust.home / "linked.toml"
    linked.write_text('projects = { "/fixture/inline" = { trust_level = "trusted" } }\n')
    trust.user.unlink()
    trust.user.symlink_to(linked)
    trust.codex_saves("/fixture/late", "trusted")
    trust.switch("linked file", {"/fixture/inline": "trusted", "/fixture/late": "trusted"})
    require(condition=trust.user.is_symlink(), message="replaced the link to the user's file")
    print("Edits to the trusted projects win, and revoked trust stays revoked.")


def check_stale_write() -> None:
    """Let a running Codex write back the config.toml it read before trust was revoked."""
    trust = TrustHome("trust-stale-write")
    trust.switch("first launch", {"/fixture/managed": "trusted"})
    read_before = trust.out.read_text()
    trust.managed.unlink()
    trust.switch("revoked trust", {})
    trust.out.write_text(read_before)
    trust.codex_saves("/fixture/late", "trusted")
    result = launch(trust.home)
    require(condition=result.returncode == 0, message=exit_report(result))
    require(
        condition=trust.levels() == {"/fixture/late": "trusted"},
        message=f"stale write left {trust.levels()!r}",
    )
    require(
        condition="/fixture/managed" not in trust.user.read_text(),
        message="stale write saved revoked trust",
    )
    print("A stale write by a running Codex does not restore revoked trust.")


def codex_writes(home: Path, edits: dict[str, Any]) -> None:
    """Save settings through Codex's own config editor."""
    requests = (
        {
            "id": 1,
            "method": "initialize",
            "params": {"clientInfo": {"name": "test", "version": "1"}},
        },
        {"method": "initialized"},
        {
            "id": "write",
            "method": "config/batchWrite",
            "params": {
                "edits": [
                    {"keyPath": key, "value": value, "mergeStrategy": "replace"}
                    for key, value in edits.items()
                ]
            },
        },
    )
    with subprocess.Popen(
        ["timeout", "30", wrapper, "app-server", "--stdio"],
        env=dict(os.environ, CODEX_HOME=str(home)),
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        text=True,
    ) as server:
        server.stdin.write("".join(json.dumps(request) + "\n" for request in requests))
        server.stdin.flush()
        reply = next((r for r in map(json.loads, server.stdout) if r.get("id") == "write"), {})
        server.stdin.close()
    require(condition="result" in reply, message=f"config/batchWrite: {reply}")


def check_saved_choices() -> None:
    home = Path.cwd() / "saved-choices"
    home.mkdir()
    base = home / "config.base.toml"
    out = home / "config.toml"

    def switch(label: str, settings: str, wanted: dict[str, Any]) -> None:
        base.write_text(settings)
        result = launch(home)
        require(condition=result.returncode == 0, message=f"{label}: {exit_report(result)}")
        actual = read_config(out)
        require(condition=actual == wanted, message=f"{label}: {actual!r} is not {wanted!r}")

    # Without a record, nothing tells Codex's keys from those of an older input.
    out.write_text("[tui]\nshow_tooltips = false\n")
    first = 'model_verbosity = "low"\n[tui]\nanimations = true\nvim_mode_default = true\n'
    switch("first launch", first, tomllib.loads(first))

    saved = {
        "tui.recap_2026_seen": True,
        "tui.animations": False,
        "notice.hide_rate_limit_model_nudge": True,
        "model_verbosity": "high",
    }
    codex_writes(home, saved)
    config = read_config(out)
    require(
        condition=config["tui"]["recap_2026_seen"] is True
        and config["tui"]["animations"] is False
        and config["model_verbosity"] == "high",
        message=f"Codex did not save its choices: {config!r}",
    )

    # The inputs win over Codex, and a key they drop goes away.
    second = 'model_verbosity = "medium"\n[tui]\nanimations = true\n'
    wanted = tomllib.loads(second)
    wanted["tui"]["recap_2026_seen"] = True
    wanted["notice"] = {"hide_rate_limit_model_nudge": True}
    switch("saved choices", second, wanted)

    third = 'model_verbosity = "low"\n'
    wanted = {
        "model_verbosity": "low",
        "notice": wanted["notice"],
        "tui": {"recap_2026_seen": True},
    }
    switch("a second switch", third, wanted)

    codex_writes(home, {"tui.recap_2026_seen": None})
    switch("an undone choice", second, tomllib.loads(second) | {"notice": wanted["notice"]})

    # A saved shortcut can take a key that an input gives to another action.
    codex_writes(home, {"tui.keymap.global.open_external_editor": "ctrl-t"})
    shortcut = {"keymap": {"global": {"open_external_editor": "ctrl-t"}}}
    notice = {"notice": wanted["notice"]}
    switch("a saved shortcut", third, tomllib.loads(third) | notice | {"tui": shortcut})
    fourth = '[tui.keymap.global]\ncopy = "ctrl-t"\n'
    switch("shortcuts from an input", fourth, tomllib.loads(fourth) | notice)

    # Codex cannot read a preset without its input, so no part of one may stay.
    fifth = '[tui.presets.1]\ninput = "/status"\n'
    switch("a preset from an input", fifth, tomllib.loads(fifth) | notice)
    codex_writes(home, {"tui.presets.1.label": "Status"})
    switch("a dropped preset", third, tomllib.loads(third) | notice)
    print("Choices that Codex saved survive a switch, and the inputs still win.")


check_saved_choices()
check_saved_trust()
check_edited_trust()
check_stale_write()
