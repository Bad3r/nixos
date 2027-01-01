# Codex configuration

Edit the Nix sources before rebuilding Home Manager.
The launcher regenerates `$CODEX_HOME/config.toml` when its input files change.
Edits made directly to that output can disappear on the next merge.

## Choose the owning file

- [Settings catalog](../../../modules/agents/codex/_default-settings.nix): optional settings and their types.
- [Site policy](../../../modules/agents/codex/_settings.nix): model selection, permissions, memory, terminal preferences, and MCP composition.
- [Plugin settings](../../../modules/agents/codex/_plugins.nix): marketplace sources. Codex and the desktop app populate the plugin caches.
- [Feature flags](../../../modules/agents/codex/_features.nix): active flags and commented alternatives from the Rust feature registry.
- [Process environment](../../../modules/agents/codex/_env.nix): environment values exported by login sessions and the Codex launcher.
- [Shared MCP registry](../../../modules/agents/mcp/servers.nix): server endpoints, commands, and client membership.
- [Execution policy](../../../modules/agents/codex/_exec-policy.nix): command approval rules and the controlled shell.
- [Telemetry](../../../modules/agents/codex/_telemetry.nix): local OpenTelemetry export, covered in [Codex telemetry](telemetry.md).

Uncomment an optional setting and supply its value to configure it.
Site policy overrides catalog values.
Keep credentials in runtime secrets or Codex's login store because Nix configuration becomes readable in the store.

## Plugin selection

The [shared plugin catalog](../../../modules/agents/_plugins.nix) lists the defaults for Codex and Claude Code and the host program each plugin needs.
Set client flag in a host module to override its default.
Disable a bundled Codex plugin in a host module.

```nix
programs.codex.extended.plugins."chrome@openai-bundled" = false;
```

An enabled client requests the plugin's `program` dependency when its plugin flag is `true`.
A `false` flag disables a plugin explicitly, and `null` omits the entry.
Disabling a plugin's `app` dependency omits the entry regardless of the client flag.

## Terminal appearance

`tui.theme` selects syntax highlighting and semantic UI colors through a renderer patch in the pinned `llm-agents` package.
The [theme producer](../../../modules/agents/codex/_theme.nix) combines Stylix syntax colors with VS Code Dark 2026 surfaces, selections, status colors, and diff backgrounds.
Change the palette sources, rebuild, and restart Codex to apply theme changes.
Themes without semantic UI scopes retain the packaged defaults.

## Package helpers

`programs.codex.extended.codeMode.enable` and `programs.codex.extended.voice.enable` add optional helpers to the pinned `llm-agents` package.
Both default to off.
Code mode adds `codex-code-mode-host`, which runs JavaScript on a prebuilt V8 library.
Codex starts that host only when the `code_mode` flag in the [feature flags](../../../modules/agents/codex/_features.nix) is also on.
Voice adds `codex-voice-host` and the GStreamer runtime it loads, on Linux only.
The [songbird host](../../../modules/hosts/songbird/codex.nix) enables both helpers.

## Desktop application

The [ChatGPT app module](../../../modules/apps/chatgpt/nixos.nix) installs OpenAI's Linux desktop application from the pinned `llm-agents` input.
Use `programs.chatgpt.extended.enable` to control installation and `programs.chatgpt.extended.package` to select its package.
After rebuilding and switching NixOS, launch the application from the desktop menu or run `chatgpt`.
Sign in with a ChatGPT account and choose ChatGPT or Codex in the application.
The desktop launches the Codex profile wrapper and shares its credential settings with the CLI.

The desktop stores its Chromium profile in `$XDG_CONFIG_HOME/Codex`.
Both clients share settings, sessions, history and memories in `$CODEX_HOME`.

Codex uses the desktop package's `node_repl` when the ChatGPT app is enabled.
The [browser environment](../../../modules/agents/codex/_node-repl.nix) selects the matching Node runtime and browser service.
The desktop session supplies its connection and identity when it starts Codex.

For CLI-only use, disable the ChatGPT app, switch generations, and restart Codex.
The launcher omits both desktop marketplaces, their plugins and `node_repl` even when mutable settings request them.
It preserves those settings and the cache for reuse.

After a cache warning or after re-enabling the app, restart ChatGPT while signed in, then restart Codex.
The next terminal launch reports a failed activation check once.
Inspect the details with `journalctl -u home-manager-vx.service -b` on Songbird.
If the session still exports a store path for `CODEX_CLI_PATH`, log out and back in to refresh the environment.

## Runtime files

The [launcher](../../../modules/agents/codex/_wrapper.nix) merges these files in order:

1. `$CODEX_HOME/config.base.toml`, generated from Nix settings.
2. `$CODEX_HOME/projects.nix.toml`, generated from declared project trust.
3. `$CODEX_HOME/trusted-projects.toml`, mutable user project trust.
4. `$CODEX_HOME/overrides.toml`, optional mutable settings that override the preceding inputs.

When you trust a folder in Codex, it saves the entry to the generated `config.toml`.
Before a rebuild of that file, the launcher copies new entries to `trusted-projects.toml`, so they survive a switch.
To revoke trust, set the folder's `trust_level` to `"untrusted"` in `trusted-projects.toml`, adding the entry if it is missing.
Changes to that input take effect on the next launch.
A rebuild also keeps what Codex saved in the `desktop`, `hooks`, `notice`, `tool_suggest` and `tui` tables of `config.toml`, such as a dismissed notice, unless an input sets the same key.
That applies to whole groups too: while an input sets any shortcut in `tui.keymap`, a rebuild resets the ones that Codex saved.
To undo a saved choice, remove its key from `config.toml`.
Configuring the shell tool's environment uses `shell_environment_policy`; launch environment values affect the Codex process itself.
After a rebuild and switch, launch Codex again to merge the new base settings.

The launcher executes the pinned Codex package directly so daemon startup and code mode use its package manifest and bundled helpers.
The launcher passes `--no-daemon` so each terminal session uses the selected package and its launch environment.

## Approval defaults and runtime overrides

The [site policy](../../../modules/agents/codex/_settings.nix) selects the approval policy and the default reviewer.
By default, the automatic reviewer handles requests for extra sandbox permissions, requests to run outside the sandbox, and commands flagged by execution rules.
Codex must request approval before retrying a blocked command outside the sandbox.

To use human approval by default, create or edit `$CODEX_HOME/overrides.toml` (normally `~/.config/codex/overrides.toml`):

```toml
approvals_reviewer = "user"
```

The override takes effect on the next launch without rebuilding or switching.
It survives regeneration of the managed configuration.
Remove the entry to restore the managed default.
Invalid TOML stops the launcher and reports the input file.

For one launch, use `codex -c 'approvals_reviewer="user"'`.
Use `codex --approve-for-me` to explicitly select automatic review for one launch.
The `/permissions` picker changes the active session without rebuilding.
Use `overrides.toml` for a persistent default.

## Unrecognized settings

Run the installed parser without starting a model turn or connecting MCP servers:

```sh
codex --strict-config app-server --stdio < /dev/null
```

The command exits nonzero and names the first unknown field.
Fix its Nix producer, rebuild, and launch again.
Codex infers MCP transport from `command` or `url`; the shared registry compiles each client's representation separately.

Recognized feature flags can still be removed no-ops.
Desktop browser and computer-use gates belong to administrator requirements, which user config cannot override.
Inspect their runtime stage:

```sh
codex features list
```

The `codex/config` flake check validates generated TOML with the pinned binary and rejects configured flags marked as removed.
Synthetic inputs exercise launcher merge precedence, regeneration, partial overrides, and recovery from malformed mutable inputs.

## Check source behavior

Use the [local Codex mirror](../../reference/local-mirrors.md) when a setting is undocumented or a documented option disagrees with the installed binary.
Inspect `ConfigToml`, `RawMcpServerConfig`, and the `FEATURES` registry for accepted fields, transport inference, and removed flags.
The environment catalog names the Rust readers for each variable.
Compare the installed version with the pinned package before copying options from a newer source revision.

[Upstream configuration reference](https://developers.openai.com/codex/config-reference/)
