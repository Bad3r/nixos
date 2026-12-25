# Herdr

Three Herdr programs have app modules:

- `herdr` is the terminal workspace manager, declared in [its app module](../../../modules/apps/herdr.nix).
- `herdr-app` is the desktop window, declared in [its app module](../../../modules/apps/herdr-app.nix).
- `herdr-core` is the terminal server with the `hc` command, declared in [its app module](../../../modules/apps/herdr-core.nix).

`herdr-app` runs its terminals in the `herdr-core` server that ships in its package.

Run `herdr` to start or reattach terminal workspaces.
Set additional TOML fields through `programs.herdr.extended.settings`; its `theme` keys override the managed theme.

## Theme

The managed `[theme.custom]` table sets every Herdr palette token from the Stylix scheme and the VS Code Dark 2026 colors in [the shared palette](../../../modules/stylix/_vscode-dark-2026.nix), with the accent, blue, and teal tokens desaturated.
The sidebar and tab bar use the terminal's default background (`reset`), so they share Kitty's translucency, and the sidebar edge is the faint `surface_dim` separator; popups use the same background inside their accent border.
Herdr has no theme files and applies these overrides over any selected built-in theme, so the theme picker in Settings has no visible effect.
Run `herdr server reload-config` after switching to apply palette changes to a running server.

## Agent integrations

Antigravity CLI, Claude Code, and Codex report sessions to Herdr through hooks in [the shared hook registry](../../../modules/agents/hooks/herdr-agent-session.nix).
Those hooks run the integration scripts directly from the pinned Herdr source.
The app module links the same scripts where `herdr integration status` looks for them, so `herdr integration install` fails for these agents instead of adding a second hook.
Integrations for other agents remain unmanaged.

## Configuration and privacy

Home Manager owns the configuration file, so change settings declaratively instead of using Herdr's configuration editor.
The managed configuration sets `onboarding = false`, because the first-run setup saves its choices into that file, and sends background notifications through the outer terminal (`ui.toast.delivery = "terminal"`).
Preserve an existing unmanaged configuration before activating the module.
Keep credentials out of module settings because generated files enter the Nix store.

The llm-agents package builds Herdr with background release, announcement, and detection-manifest requests off.
Remote attach and `herdr server update-agent-manifests` still download from herdr.dev when run.
Plugins, hooks, and coding agents keep their own network behavior.

The launcher disables diagnostic log events through `HERDR_LOG`.
Herdr can still create empty log files and stores session state, including workspace and terminal information.

The source review covers the pinned Herdr CLI, without establishing privacy guarantees for plugins or child processes.
Recheck outbound request paths when updating the package.

## herdr-app privacy

Upstream `herdr-app` keeps a daily usage report with an install id and the agents, layouts, mods, and commands used.
The llm-agents package builds it with usage collection, update checks, and release-note downloads off.
Each start deletes `~/.config/herdr-app/telemetry/`.
User-written mods can still open network connections, load images, and run commands.

The package appends its `herdr-core` to PATH, which keeps the app from running the core installer.
The system-wide `herdr-core` comes first on PATH; both come from the same llm-agents pin.

## herdr-app theme and fonts

The app module links `~/.config/herdr-app/themes/vscode-dark-2026.json`.
The theme maps every herdr-app color token to the Stylix scheme and the VS Code Dark 2026 colors in [the shared palette](../../../modules/stylix/_vscode-dark-2026.nix).
Its terminal ANSI colors come from [the shared VS Code Dark 2026 ANSI palette](../../../modules/stylix/_vscode-dark-2026-ansi.nix) that Kitty uses.

herdr-app writes `settings.json` from its zoom keys, Settings screen, and first-run setup.
Activation therefore merges the managed keys from [the app module](../../../modules/apps/herdr-app.nix) into that file instead of linking it.
They set the theme, the appearance from the Stylix polarity, and the Stylix monospace and sans-serif fonts.
Each activation restores these keys, so in-app changes to the theme, appearance, or fonts last until then.
Other settings stay under the app's control.
A `settings.json` that is not a JSON object moves aside to `settings.json.<timestamp>.hm.bk`.
Activation creates a missing `settings.json`, which skips the app's first-start zoom.

A theme picked in the app is saved per layout under `layouts/.state/` and overrides `settings.json`.
Activation removes those picks from the saved files.
An open window keeps the pick of its shown layout in memory, so activation sends it `herdr-app do app.theme` instead.
That window then saves `vscode-dark-2026` as the dark half of its pick.
Restart Herdr when activation reports that the window did not answer.
The shipped Terminals and Herdr 98 layouts set their own themes in their layout files, which activation leaves alone.

## herdr-core

`hc` runs programs and coding agents in terminals that outlive their viewers.
`herdr-core` contains no telemetry.
It contacts `releases.herdr.dev` only for installs on machines added with `hc machine add`.
Update it through the flake.

The core and each terminal run as systemd user services.
The core asks logind to enable linger on each start.
The polkit policy in [the polkit module](../../../modules/security/polkit.nix) refuses that request.
The core and its terminals therefore stop when the last session of the owner ends.
Terminals started with `hc run --keep` return as a fresh shell at the next core start.

<https://herdr.dev/docs/configuration/>
