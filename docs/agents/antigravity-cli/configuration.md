# Antigravity CLI and Hub configuration

Edit the Nix modules before rebuilding Home Manager.
Activation merges declared keys into `~/.gemini/config/` and `~/.gemini/antigravity-cli/settings.json` while keeping runtime state intact.

## Choose the owning file

- [CLI module](../../../modules/agents/antigravity-cli/nixos.nix): patches the `agy` binary at build time (`binaryPatches`), sets `TEMPLATE_DATA_DIR` to the rendered templates, routes API calls through the local proxy, wraps the controlled shell, and registers `antigravity-cli` plugin options.
- [Binary patches](../../../modules/agents/antigravity-cli/_binary-patches.nix): lists the patch sets that `GravityFalls` (`https://github.com/Bad3r/GravityFalls`) applies to the `agy` ELF.
- [Local proxy](../../../modules/agents/antigravity-cli/_proxy.nix): configures the `antigravity-proxy` user service, [the mitmproxy addon](../../../modules/agents/antigravity-cli/_proxy_overrides.py), [the server guidelines pin](../../../modules/agents/antigravity-cli/_server-guidelines.sha256), and wrapper environment pinning.
- [Hub module](../../../modules/apps/antigravity-hub/nixos.nix): passes `--dev_mode` to the Hub Language Server, pins proxy and template variables across login-shell merging, wraps `antigravity` with the controlled shell, sets the Hub server port, and draws the window and tray icons from [the Stylix template](../../../modules/stylix/icons/antigravity.svg.mustache).
- [Telemetry policy](../../../modules/agents/antigravity-cli/_telemetry.nix): disables Hub Language Server and `agy acp` telemetry, CLI auto-updates, `chrome-devtools-mcp` checks, and Hub update polling.
- [Controlled shell](../../../modules/agents/antigravity-cli/_shell.nix): restores pre-proxy environment variables for agent commands, runs `direnv`, exports per-conversation `TMPDIR`, shims `rm` to trash, and records each command in atuin history when the atuin app is enabled.
- [Home Manager module](../../../modules/agents/antigravity-cli/home.nix): defines the `antigravity-proxy` user systemd service and compiles instructions, skills, permissions, hooks, MCP servers, and plugin state.
- [Shared system prompt](../../../modules/agents/system-prompt.nix): renders `~/.gemini/config/AGENTS.md` with `ask_question`, `sbx`, and `spannercg` settings.
- [CLI settings](../../../modules/agents/antigravity-cli/_settings.nix): declares non-permission `agy` settings for `settings.json`.
- [Permissions policy](../../../modules/agents/antigravity-cli/_permissions.nix): defines `allow`, `ask`, and `deny` rules for CLI settings and Hub grants.
- [Activation merger](../../../modules/agents/antigravity-cli/_activation.nix): installs missing marketplace plugins, merges declared JSON keys atomically, and repoints the `agentapi` shims.
- [Shared plugin catalog](../../../modules/agents/_plugins.nix): sets default plugin enablement for `antigravity-cli`.
- [Shared MCP registry](../../../modules/agents/mcp/servers.nix): defines server endpoints, wrappers, and client membership compiled by [the MCP compiler](../../../modules/agents/mcp.nix).
- [Shared hook registry](../../../modules/agents/hooks.nix): generates `PreInvocation` session reporting, `PreToolUse` scratch and `bash -c` wrapper validation, round reports across `PreInvocation`, `PostToolUse`, and `Stop`, and `Stop` desktop toasts.
- [Shared skill registry](../../../modules/agents/skills.nix): compiles standalone skills into `~/.gemini/config/skills/`.

## Shared and CLI-only files

`antigravity-cli` and `antigravity-hub` share `~/.gemini/config/` for `AGENTS.md`, `skills/`, `hooks.json`, `mcp_config.json`, and `config.json`.
Enabling `antigravity-hub` without `antigravity-cli` writes that shared root and `~/.config/Antigravity/app_storage.json` while leaving `~/.gemini/antigravity-cli/settings.json` untouched.
`~/.gemini/config/.nix-managed.json` tracks Nix-owned keys across all managed JSON targets.
Dropping a Nix declaration removes its tracked entry on the next switch while leaving user entries, `trustedWorkspaces`, Hub orchestrator model IDs, and `installedFrom` metadata intact.
Activation also deletes manual `herdr` hook blocks that conflict with declarative ownership.

## Hub theme and mirrored settings

With `antigravity-hub` enabled, Stylix owns `userSettings.themeMode` and the seeds for its polarity in `config.json`.
[The Hub mirror helper](../../../modules/agents/antigravity-cli/_hub-settings.nix) mirrors matching CLI keys from `_settings.nix` into `userSettings`.
Commenting out a source key drops its Hub mirror on the next switch.
`app_storage.json` pins `jetski.typeface` to `system`, so the Hub renders with the fontconfig sans-serif face.
A preset or color picked in Settings > Appearance lasts until the next switch.

## Telemetry and update checks

`agy` accepts `--disable_telemetry` only on `acp`, so the wrapper injects it there and rejects falsy overrides before `--`.
Every patch set applies by default.
Root `agy` sessions (TUI, `-p`, `--hub`) have no telemetry flag, so the `telemetry` patch sets `DisableTelemetry` in the in-process Language Server and the CLI.
The CLI and Hub wrappers export `DISABLE_TELEMETRY=1`, because the Modern Web Guidance plugin's command-line tool otherwise sends its search queries to Google.
The `auto_update` patch makes the background updater return before it checks for a release.
The `file_watcher_log` patch drops the `file_watcher.go:194` log line that floods the log at shutdown.
The `risk_monitors` patch bypasses `jetski.getMendelConfig` in `jetski.getMonitorsConfig` so monitor evaluation falls back to the empty manager.
The `static_prompts` patch loads four compiled static prompt sections from `system_prompts` templates: `browser_safety`, `chrome_default_profile`, `work_efficiently`, and `non_interactive_mode`.
The `script_guard` patch bypasses `CheckScriptGuard` inside `WebviewBrowserTool.executeScript`.
The `raw_prompts` patch routes compiled `RawContent` sections, colliding protocol prompts under `extracted/`, and built-in `teamwork` and `owl` agent prompts under `builtin_agents/` through `TEMPLATE_DATA_DIR`.
The `hooks` patch keeps upstream `steer_framing` while supporting per-hook constructor disabling in `prehooks.init` and `posthooks.init`.
The `builtins` patch ungates all Mendel-gated built-in skills and plugins (`ungateAllSkills`) and supports disabling built-in skills, agents, or `mixins` sections.
The `internal_url_policy` patch disables the `InternalURLPolicy` blocklist checks in `urlutils` and `permissions`.
The `template_overrides` patch runs in `local-first` mode, so a section's own template loads before server model prompt sections, `snapshotmendelfp`, and server Mendel overrides.
The server text applies only when that load fails.
Without server text, a failed load stops the conversation or, as with `work_efficiently`, silently uses the built-in text.
A section whose file is missing from `TEMPLATE_DATA_DIR` uses the template embedded in `agy`, and an empty server section can still remove a section from the prompt.
Edit prompts and assets directly in the [local template tree](../../../modules/agents/antigravity-cli/templates/).
For text shared by several agents, edit the [included fragment](../../../modules/agents/antigravity-cli/templates/fragments/builtin_agents/).
For a change specific to one agent, edit its [template source](../../../modules/agents/antigravity-cli/templates/builtin_agents/).
The CLI and Hub load the flat directory rendered from these files.
The `antigravity-cli/binary-patches` check compares the rendered file list with the templates and assets extracted from the pinned CLI.
The `antigravity-cli/prompt-templates` check sends a prompt through the wrapped CLI to a local stand-in for the Gemini API and looks for the local templates in the system prompt.
It covers only the sections of a print-mode system prompt, not agent, browser, or model-specific templates.
Set `templatesDir` to a Nix path or package to render a complete replacement tree.
An absolute path string points directly to an existing flat runtime tree.
A section without a template keeps its built-in string.
The local `browser_safety` template keeps the built-in Prohibited Actions and Content Safety blocks; edit `templates/system_prompts/browser_safety.tmpl` to change them.
The `dev_mode` patch enables `TEMPLATE_DATA_DIR` prompt overrides and `SetMendelFlagOverrides`, and serves `/debug/pprof` and `/metrics` on the loopback ports without a CSRF token.
The `browser_local_network` patch unblocks loopback and LAN addresses in `browser.localNetworkBlocked` and `headless.(*localPortDenylist)` checks.
The `native_memory` patch controls `Server.nativeMemoryStatus` and `Store.NativeMemoryAvailable` at upstream behavior unless overridden.
The `gomaxprocs` patch bypasses `language_server.setUpGoMaxProcs` so `GOMAXPROCS` is not clamped to four threads.
The `config_ask` patch controls the nine inlined `SettingsModel` `cli-enable-config-ask` gates for `/config` AI ask mode at upstream behavior unless overridden.
The `remote_plugin_sync` patch controls `language_server.remotePluginSyncEnabled` at upstream behavior unless overridden.
Override those three gates through `programs."antigravity-cli".extended.{nativeMemory,configAsk,remotePluginSync}` in [the CLI module](../../../modules/agents/antigravity-cli/nixos.nix).
A non-`upstream` value fails evaluation unless `binaryPatches` lists the matching patch set.
`GravityFalls` locates sites dynamically and fails closed when an expected Go symbol, RTTI offset, or instruction layout changes.
`binaryPatches = [ ]` installs the release unpatched.
`agy remote-control start` resolves the unwrapped store binary via `/proc/self/exe`, and Hub SSH windows run remote Language Server binaries.

## agentapi shims

`agy` and the Hub Language Server write `bin/agentapi` into their data directory from the running binary's store path whenever an agent runs a command, and put that directory first on the command's `PATH`.
Each switch repoints `~/.gemini/antigravity-cli/bin/agentapi` and the IDE copy in `~/.gemini/antigravity-ide/` at `/run/current-system/sw/bin/agy`, and `~/.gemini/antigravity/bin/agentapi` at the Hub's unwrapped `.language_server-wrapped`.
The Hub's `language_server` wrapper appends server flags, so the shim skips it.
The next agent command rewrites the shim with the current store path, which stays valid until the following switch.

## Plugins and MCP servers

Override plugins per host under `programs."antigravity-cli".extended.plugins`.
On activation, when `antigravity-cli` is enabled and Google endpoints respond, missing non-builtin plugins install via `agy plugin install`.
`plugins.<name>.enabled` then merges into `~/.gemini/config/config.json` without overwriting `.installedFrom`.
[The MCP compiler](../../../modules/agents/mcp.nix) writes remote servers under `serverUrl`, sets `timeoutSeconds` only past 180 seconds, and strips client-specific keys.
The Google Developer Knowledge plugin's `knowledge` server authenticates with Application Default Credentials (`google_credentials`).
[The secret module](../../../modules/home/google-developer-knowledge-secrets.nix) renders a service-account key from `secrets/google-developer-knowledge-mcp.yaml` to `~/.local/share/google-developer-knowledge/service-account.json`.
Both launchers export `GOOGLE_APPLICATION_CREDENTIALS` to that file when the variable is unset and the file is readable.

## Controlled shell and permissions

Both launchers prepend the controlled `bash` wrapper and `rm` trash shim to `PATH` and default `TMPDIR` to `sessions/.harness` under the agent scratch root.
Every wrapper call strips its own directory from `PATH` so nested `bash` calls reach the real shell.
It sets per-conversation `TMPDIR` from `ANTIGRAVITY_CONVERSATION_ID` and falls back to `/tmp` when the scratch root is unwritable inside a sandbox.
It unsets `GOOGLE_APPLICATION_CREDENTIALS` when the variable names the managed service-account key.
Agent commands then do not authenticate as that account by default.
Permissions evaluate `action(target)` rules (`read_file`, `write_file`, `read_url`, `command`, `mcp`) with `deny > ask > allow` precedence.
Allowed `read_file`, `write_file`, and `read_url` targets also populate the Linux terminal sandbox mounts and outbound domain allowlist.

## Prompt templates and local proxy

Gen4 models receive a server-pushed `template__system_prompts__guidelines` override in `fetchAvailableModels`.
Under `local-first`, that override applies only when the local `guidelines.tmpl` fails to load.
The `antigravity-proxy` user service runs `mitmdump` on loopback with `allow_hosts` restricted to Google's Antigravity API endpoints so unrelated traffic tunnels untouched.
Its addon verifies the server guidelines template against [the pinned hash](../../../modules/agents/antigravity-cli/_server-guidelines.sha256) and strips the override as a second safeguard for the shipped `system_prompts/guidelines.tmpl`.
On template drift, an unexpected `template__*` key, or a failed check, the proxy returns HTTP 502.
It saves a drifted server template under `~/.local/state/antigravity-proxy/drift/`.
On startup, the service writes `~/.local/state/antigravity-proxy/bundle.pem` and `spki.txt` before signaling systemd readiness.
Both launchers fail closed if those CA artifacts are missing, while utility `agy` subcommands such as `plugin` and `--help` bypass the proxy.
The Hub `language_server` wrapper restores pinned proxy, template, and `GOOGLE_APPLICATION_CREDENTIALS` variables after Electron merges the login-shell environment, and [the controlled shell](../../../modules/agents/antigravity-cli/_shell.nix) restores the caller's original environment before running agent commands.
Configure overrides under `programs."antigravity-cli".extended.proxy` and `templatesDir`.

## Validation

Build the Antigravity activation, shim, binary patch, prompt template, proxy, shell wrapper, and shared hook checks before switching:

```sh
nix build --accept-flake-config --no-link \
  '.#checks.x86_64-linux."antigravity-cli/activation-merge"' \
  '.#checks.x86_64-linux."antigravity-cli/agentapi-shims"' \
  '.#checks.x86_64-linux."antigravity-cli/binary-patches"' \
  '.#checks.x86_64-linux."antigravity-cli/prompt-templates"' \
  '.#checks.x86_64-linux."antigravity-cli/proxy-overrides"' \
  '.#checks.x86_64-linux."antigravity-cli/shell-wrapper"' \
  '.#checks.x86_64-linux."agents/hooks/backup-guard"' \
  '.#checks.x86_64-linux."agents/hooks/scratch-guard"' \
  '.#checks.x86_64-linux."agents/hooks/shell-wrapper-guard"' \
  '.#checks.x86_64-linux."agents/hooks/round-report"' \
  '.#checks.x86_64-linux."agents/hooks/antigravity-notify"'
```

<https://antigravity.google/docs>
