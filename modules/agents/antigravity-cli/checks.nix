{
  config,
  inputs,
  lib,
  ...
}:
let
  telemetry = import ./_telemetry.nix;
  binaryPatches = import ./_binary-patches.nix;
  proxy = import ./_proxy.nix;
in
{
  perSystem =
    { pkgs, system, ... }:
    let
      scratchDir = config.flake.lib.agents.scratchDir;
      defaultTemplatesDir =
        (import ./_templates.nix {
          inherit pkgs;
          gravityFalls = inputs.gravityfalls;
        }).default;
      json = name: value: pkgs.writeText name (builtins.toJSON value);

      activation = import ./_activation.nix {
        inherit lib pkgs;
        mcpServersFile = null;
        hooksFile = null;
        pluginsFile = null;
        userSettingsFile = null;
        stateFile = null;
        hubStorageFile = null;
      };
      inherit (activation) applyConfig agentapiShimsScript;

      shell = import ./_shell.nix {
        inherit lib pkgs;
        scratchDir = "/nonexistent/agy-shell-check-missing";
        atuin = null;
      };

      # Logs each history call; ATUIN_STUB_START_STATUS and ATUIN_STUB_END_STATUS make a call fail.
      atuinStub = pkgs.writeShellScriptBin "atuin" ''
        printf '%s\n' "$*" >>"$ATUIN_STUB_LOG"
        case "$2" in
          start)
            [ "''${ATUIN_STUB_START_STATUS:-0}" -eq 0 ] || exit "$ATUIN_STUB_START_STATUS"
            printf 'stub-id\n'
            ;;
          end) exit "''${ATUIN_STUB_END_STATUS:-0}" ;;
        esac
      '';
      shellAtuin = import ./_shell.nix {
        inherit lib pkgs;
        scratchDir = "/nonexistent/agy-shell-check-missing";
        atuin = atuinStub;
      };

      # Runs as root of its own user and mount namespace: its tmpfs mounts and trash stay in the
      # build's temp dir and vanish with the namespace.
      mountGuardFixture = pkgs.writeShellApplication {
        name = "rm-shim-mount-guard-fixture";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gnugrep
          pkgs.util-linux
        ];
        text = ''
          shim=${shell.rmShim}/bin/rm
          work="$1"
          fail() {
            echo "FAIL: $*" >&2
            exit 1
          }
          # The shim must exit 1 and name the reason; the mounts keep their data either way.
          refused() {
            local want="$1" rc=0
            shift
            "$shim" "$@" 2>"$work/err" || rc=$?
            [ "$rc" -eq 1 ] || fail "rm $* exited $rc, expected 1: $(cat "$work/err")"
            grep -Fq -- "$want" "$work/err" || fail "rm $* stderr lacks '$want': $(cat "$work/err")"
            [ -f "$work/mp/keep" ] || fail "rm $* lost the data in $work/mp"
            [ -f "$work/nest/mp/keep" ] || fail "rm $* lost the data in $work/nest/mp"
          }

          mkdir -p "$work/mp" "$work/nest/mp" "$work/moved/mp" "$work/sub" "$work/elsewhere/x" "$work/elsewhere/mp"
          for mp in "$work/mp" "$work/nest/mp" "$work/moved/mp"; do
            mount -t tmpfs mount-guard-fixture "$mp"
            echo keep >"$mp/keep"
          done
          ln -s "$work/elsewhere/x" "$work/link"
          touch "$work/plain-sibling"

          # (a) A mount point operand is skipped while its plain sibling is trashed.
          refused "'$work/mp' is a mount point" -rf -- "$work/mp" "$work/plain-sibling"
          [ ! -e "$work/plain-sibling" ] || fail "plain sibling of a mount point still present"
          [ -e "$XDG_DATA_HOME/Trash/files/plain-sibling" ] || fail "plain sibling of a mount point not in the trash"

          # (b) --one-file-system keeps a directory that holds a mount.
          refused "mount point '$work/nest/mp' lies inside '$work/nest' (--one-file-system)" \
            -rf --one-file-system -- "$work/nest"

          # (c) Spellings that trash-put normalizes to the mount point. For link/../mp the kernel
          # finds the plain elsewhere/mp, but trash-put moves the normalized path.
          for op in "$work/sub/../mp" "$work/mp/." "$work/mp/" "$work/link/../mp"; do
            refused "'$op' is a mount point" -rf -- "$op"
          done

          # (d) Relative operands resolve against the working directory.
          cd "$work"
          refused "'mp' is a mount point" -rf mp
          refused "'link/../mp' is a mount point" -rf link/../mp
          refused "mount point '$work/nest/mp' lies inside 'nest' (--one-file-system)" -rf --one-file-system nest

          # (e) Without --one-file-system the directory moves whole, mount included, like rm -r.
          "$shim" -rf -- moved || fail "rm -rf moved exited $?"
          [ ! -e "$work/moved" ] || fail "directory holding a mount still present"
          [ -f "$XDG_DATA_HOME/Trash/files/moved/mp/keep" ] || fail "directory holding a mount not trashed whole"
        '';
      };

      mcpTemplate = json "mcp-template.json" {
        sbx = {
          command = "/nix/store/sbx/bin/sbx-mcp";
          args = [ ];
        };
        deepwiki = {
          serverUrl = "https://mcp.deepwiki.com/mcp";
        };
      };
      hooksTemplate = json "hooks-template.json" {
        herdr-antigravity-session = {
          PreInvocation = [
            {
              type = "command";
              command = "/nix/store/herdr/bin/herdr-antigravity-session";
              timeout = 10;
            }
          ];
        };
        scratch-guard = {
          PreToolUse = [
            {
              matcher = "write_file|edit_file|run_command";
              hooks = [
                {
                  type = "command";
                  command = "/nix/store/guard/bin/agent-scratch-guard";
                  timeout = 10;
                }
              ];
            }
          ];
        };
      };
      pluginsTemplate = json "plugins-template.json" {
        cloudflare = true;
        egm = false;
        swarm = true;
      };
      userSettingsTemplate = json "user-settings-template.json" {
        globalPermissionGrants = {
          allow = [ "command(git)" ];
          ask = [ "command(git push --force)" ];
          deny = [ "command(/bin/rm)" ];
        };
        themeMode = "THEME_MODE_DARK";
        customThemeSeedsDark = {
          background = "#121314";
          foregroundOverride = "#bbbebf";
          primary = "#3994bc";
        };
      };
      cliSettingsTemplate = json "cli-settings-template.json" {
        agentMode = "auto";
        toolPermission = "proceed-in-sandbox";
        permissions = {
          allow = [ "command(git)" ];
          ask = [ "command(git push --force)" ];
          deny = [ "command(/bin/rm)" ];
        };
      };
      hubStorageTemplate = json "hub-storage-template.json" telemetry.hubStorage;
      stateTemplate = json "state-template.json" {
        version = 1;
        mcpServers = [
          "deepwiki"
          "sbx"
        ];
        hooks = [
          "herdr-antigravity-session"
          "scratch-guard"
        ];
        plugins = [
          "cloudflare"
          "egm"
          "swarm"
        ];
        cliSettings = [
          "agentMode"
          "permissions"
          "toolPermission"
        ];
        userSettings = [
          "customThemeSeedsDark"
          "themeMode"
        ];
      };

      reducedMcpTemplate = json "mcp-reduced.json" {
        sbx = {
          command = "/nix/store/sbx/bin/sbx-mcp";
          args = [ ];
        };
      };
      reducedHooksTemplate = json "hooks-reduced.json" {
        scratch-guard = {
          PreToolUse = [
            {
              matcher = "write_file|edit_file|run_command";
              hooks = [
                {
                  type = "command";
                  command = "/nix/store/guard/bin/agent-scratch-guard";
                  timeout = 10;
                }
              ];
            }
          ];
        };
      };
      reducedUserSettingsTemplate = json "user-settings-reduced.json" {
        globalPermissionGrants.allow = [ "command(git)" ];
      };
      reducedPluginsTemplate = json "plugins-reduced.json" {
        cloudflare = true;
      };
      reducedCliTemplate = json "cli-reduced.json" {
        agentMode = "auto";
      };
      reducedHubTemplate = json "hub-reduced.json" { };
      reducedStateTemplate = json "state-reduced.json" {
        version = 1;
        mcpServers = [ "sbx" ];
        hooks = [ "scratch-guard" ];
        plugins = [ "cloudflare" ];
        cliSettings = [ "agentMode" ];
        userSettings = [ ];
      };

      liveMcp = json "live-mcp.json" {
        mcpServers = {
          "google-developer-knowledge_google-developer-knowledge".disabled = true;
          custom-local.command = "keep-me";
        };
      };
      liveHooks = json "live-hooks.json" {
        herdr.PreInvocation = [
          {
            type = "command";
            command = "bash '/home/vx/.gemini/config/hooks/herdr-agent-state.sh' session";
            timeout = 10;
          }
        ];
        user-custom.PreInvocation = [
          {
            type = "command";
            command = "echo custom";
          }
        ];
      };
      liveConfig = json "live-config.json" {
        plugins = {
          cloudflare.installedFrom = {
            id = "antigravity-plugins-partners/plugin/cloudflare";
            marketplace = "antigravity-plugins-partners";
            version = "1.0.4";
          };
        };
        sidecars."swarm/swarm_board".projectId = "6d5a6539-3b2c-4eee-8a29-dfbef460159a";
        userSettings = {
          customThemeSeedsDark = {
            primary = "#007acc";
            codeForegroundOverride = "#ffffff";
          };
          customThemeSeedsLight.primary = "#007acc";
          globalPermissionGrants.allow = [ "stale_rule" ];
        };
      };
      liveCliSettings = json "live-cli-settings.json" {
        agentMode = "accept-edits";
        toolPermission = "always-proceed";
        model = "Orchestrator (Neon)";
        orchestrator.planner = "Gemini 4 Carbon (High)";
        trustedWorkspaces = [ "/home/vx/nixos" ];
      };
      liveHubStorage = json "live-hub-storage.json" {
        "enable-wcv-three-layer-stack" = "true";
        autoCheckForUpdates = "true";
        runInBackground = "false";
      };
    in
    {
      checks = {
        "antigravity-cli/activation-merge" =
          pkgs.runCommandLocal "antigravity-cli-activation-merge"
            {
              passthru.runtimeCheck = true;
              nativeBuildInputs = [ pkgs.jq ];
            }
            ''
              set -euo pipefail
              apply() {
                PATH="/nonexistent" ${lib.getExe applyConfig} \
                  ${mcpTemplate} \
                  ${hooksTemplate} \
                  ${pluginsTemplate} \
                  ${userSettingsTemplate} \
                  ${stateTemplate} \
                  ${cliSettingsTemplate} \
                  ${hubStorageTemplate}
              }
              check_state() {
                local actual_file=$1 template_file=$2 hub_target=$3 hub_tpl=''${4:-${hubStorageTemplate}} expected_file
                expected_file=$(mktemp)
                jq -cS --arg target "$hub_target" --slurpfile hub "$hub_tpl" '
                  ($hub[0] | keys) as $keys
                  | . + {
                      hubStorageByTarget: (
                        if ($keys | length) > 0 and $target != "" then
                          { ($target): $keys }
                        else
                          {}
                        end
                      )
                    }
                ' "$template_file" >"$expected_file"
                cmp "$expected_file" "$actual_file"
                rm -f -- "$expected_file"
              }
              check() {
                local file=$1 query=$2 expected=$3 actual
                actual=$(jq -cS "$query" "$file")
                if [ "$actual" != "$expected" ]; then
                  echo "FAIL: $file: $query: expected $expected, got $actual" >&2
                  exit 1
                fi
              }
              seed() {
                unset XDG_CONFIG_HOME
                export HOME=$PWD/$1
                mkdir -p "$HOME"
              }
              put() {
                mkdir -p "$(dirname "$2")"
                install -m 600 "$1" "$2"
              }

              # 1. First run replaces stale rules, preserves provenance and runtime prefs.
              seed initial
              put ${liveMcp} "$HOME/.gemini/config/mcp_config.json"
              put ${liveHooks} "$HOME/.gemini/config/hooks.json"
              put ${liveConfig} "$HOME/.gemini/config/config.json"
              put ${liveCliSettings} "$HOME/.gemini/antigravity-cli/settings.json"
              put ${liveHubStorage} "$HOME/.config/Antigravity/app_storage.json"
              apply

              mcp="$HOME/.gemini/config/mcp_config.json"
              hooks="$HOME/.gemini/config/hooks.json"
              cfg="$HOME/.gemini/config/config.json"
              cli="$HOME/.gemini/antigravity-cli/settings.json"
              hub="$HOME/.config/Antigravity/app_storage.json"
              state="$HOME/.gemini/config/.nix-managed.json"

              check "$mcp" '.mcpServers["google-developer-knowledge_google-developer-knowledge"].disabled' true
              check "$mcp" '.mcpServers["custom-local"].command' '"keep-me"'
              check "$mcp" '.mcpServers.deepwiki.serverUrl' '"https://mcp.deepwiki.com/mcp"'

              check "$hooks" 'has("herdr")' false
              check "$hooks" 'has("herdr-antigravity-session")' true
              check "$hooks" 'has("scratch-guard")' true
              check "$hooks" '.["user-custom"].PreInvocation[0].command' '"echo custom"'

              check "$cfg" '.plugins.cloudflare.installedFrom.marketplace' '"antigravity-plugins-partners"'
              check "$cfg" '.plugins.cloudflare.enabled' true
              check "$cfg" '.plugins.egm.enabled' false
              check "$cfg" '.plugins.swarm.enabled' true
              check "$cfg" '.sidecars["swarm/swarm_board"].projectId' '"6d5a6539-3b2c-4eee-8a29-dfbef460159a"'
              check "$cfg" '.userSettings.customThemeSeedsDark' '{"background":"#121314","foregroundOverride":"#bbbebf","primary":"#3994bc"}'
              check "$cfg" '.userSettings.customThemeSeedsLight.primary' '"#007acc"'
              check "$cfg" '.userSettings.themeMode' '"THEME_MODE_DARK"'
              check "$cfg" '.userSettings.globalPermissionGrants.allow' '["command(git)"]'

              check "$cli" '.agentMode' '"auto"'
              check "$cli" '.toolPermission' '"proceed-in-sandbox"'
              check "$cli" '.model' '"Orchestrator (Neon)"'
              check "$cli" '.orchestrator.planner' '"Gemini 4 Carbon (High)"'
              check "$cli" '.trustedWorkspaces' '["/home/vx/nixos"]'
              check "$hub" '.autoCheckForUpdates' '"false"'
              check "$hub" '.["enable-wcv-three-layer-stack"]' '"true"'
              check "$hub" '.runInBackground' '"false"'
              check_state "$state" ${stateTemplate} "$hub"

              for f in "$mcp" "$hooks" "$cfg" "$cli" "$hub" "$state"; do
                [ "$(stat -c %a "$f")" = "600" ]
              done

              # 2. Second run is byte-for-byte idempotent and preserves inodes when nothing changed.
              cp "$mcp" mcp.first
              cp "$hooks" hooks.first
              cp "$cfg" cfg.first
              cp "$cli" cli.first
              cp "$hub" hub.first
              hub_inode="$(stat -c %i "$hub")"
              cfg_inode="$(stat -c %i "$cfg")"
              state_inode="$(stat -c %i "$state")"
              apply
              cmp mcp.first "$mcp"
              cmp hooks.first "$hooks"
              cmp cfg.first "$cfg"
              cmp cli.first "$cli"
              cmp hub.first "$hub"
              [ "$(stat -c %i "$hub")" = "$hub_inode" ]
              [ "$(stat -c %i "$cfg")" = "$cfg_inode" ]
              [ "$(stat -c %i "$state")" = "$state_inode" ]

              # 2b. Mixed .herdr preserves custom entries while stripping the legacy herdr-agent-state.sh hook.
              jq --arg legacyCmd "bash '/home/vx/.gemini/config/hooks/herdr-agent-state.sh' session" '.herdr = {
                PreInvocation: [
                  { type: "command", command: $legacyCmd, timeout: 10 },
                  { type: "command", command: "echo keep-herdr-custom" }
                ],
                PostToolUse: [
                  { matcher: "run_command", hooks: [ { type: "command", command: "echo keep-post" } ] }
                ]
              }' "$hooks" >"$hooks.mixed"
              mv "$hooks.mixed" "$hooks"
              chmod 0600 "$hooks"
              apply
              check "$hooks" '.herdr.PreInvocation | length' 1
              check "$hooks" '.herdr.PreInvocation[0].command' '"echo keep-herdr-custom"'
              check "$hooks" '.herdr.PostToolUse[0].matcher' '"run_command"'

              # 3. Dropping entries removes only Nix-managed keys and keeps installedFrom on plugins.
              ${lib.getExe applyConfig} \
                ${reducedMcpTemplate} \
                ${reducedHooksTemplate} \
                ${reducedPluginsTemplate} \
                ${reducedUserSettingsTemplate} \
                ${reducedStateTemplate} \
                ${reducedCliTemplate} \
                ${reducedHubTemplate}
              check "$mcp" '.mcpServers | has("deepwiki")' false
              check "$mcp" '.mcpServers | has("custom-local")' true
              check "$hooks" 'has("herdr-antigravity-session")' false
              check "$hooks" 'has("user-custom")' true
              check "$cfg" '.plugins | has("swarm")' false
              check "$cfg" '.plugins | has("egm")' false
              check "$cfg" '.plugins.cloudflare.enabled' true
              check "$cfg" '.userSettings | has("customThemeSeedsDark")' false
              check "$cfg" '.userSettings | has("themeMode")' false
              check "$cfg" '.userSettings.customThemeSeedsLight.primary' '"#007acc"'
              check "$cfg" '.userSettings.globalPermissionGrants.allow' '["command(git)"]'
              check "$cli" 'has("toolPermission")' false
              check "$cli" '.model' '"Orchestrator (Neon)"'
              check "$hub" 'has("autoCheckForUpdates")' false
              check "$hub" '.["enable-wcv-three-layer-stack"]' '"true"'
              check "$hub" '.runInBackground' '"false"'

              # 4. Hub-only/CLI-only mode omits disabled app files while retaining ownership across transitions.
              seed hub-only
              export XDG_CONFIG_HOME="$HOME/xdg-custom"
              ${lib.getExe applyConfig} \
                ${mcpTemplate} \
                ${hooksTemplate} \
                ${pluginsTemplate} \
                ${userSettingsTemplate} \
                ${stateTemplate} \
                "" \
                ${hubStorageTemplate}
              [ ! -e "$HOME/.gemini/antigravity-cli/settings.json" ]
              check "$HOME/.gemini/config/config.json" '.plugins.cloudflare.enabled' true
              check "$XDG_CONFIG_HOME/Antigravity/app_storage.json" '.autoCheckForUpdates' '"false"'
              [ "$(stat -c %a "$XDG_CONFIG_HOME/Antigravity")" = "700" ]
              [ "$(stat -c %a "$XDG_CONFIG_HOME/Antigravity/app_storage.json")" = "600" ]

              # Explicit xdgConfigHome argument overrides XDG_CONFIG_HOME (matching HM service behavior).
              explicit_xdg="$HOME/xdg-explicit"
              ${lib.getExe applyConfig} \
                ${mcpTemplate} \
                ${hooksTemplate} \
                ${pluginsTemplate} \
                ${userSettingsTemplate} \
                ${stateTemplate} \
                "" \
                ${hubStorageTemplate} \
                "$explicit_xdg"
              check "$explicit_xdg/Antigravity/app_storage.json" '.autoCheckForUpdates' '"false"'
              [ "$(stat -c %a "$explicit_xdg/Antigravity")" = "700" ]

              seed cli-hub-cli
              ${lib.getExe applyConfig} \
                ${mcpTemplate} \
                ${hooksTemplate} \
                ${pluginsTemplate} \
                ${userSettingsTemplate} \
                ${stateTemplate} \
                ${cliSettingsTemplate} \
                ${hubStorageTemplate}
              ${lib.getExe applyConfig} \
                ${mcpTemplate} \
                ${hooksTemplate} \
                ${pluginsTemplate} \
                ${userSettingsTemplate} \
                ${reducedStateTemplate} \
                "" \
                ""
              check "$HOME/.gemini/config/.nix-managed.json" '.cliSettings' '["agentMode","permissions","toolPermission"]'
              check "$HOME/.gemini/config/.nix-managed.json" '.hubStorageByTarget[$ENV.HOME + "/.config/Antigravity/app_storage.json"]' '["autoCheckForUpdates"]'
              ${lib.getExe applyConfig} \
                ${reducedMcpTemplate} \
                ${reducedHooksTemplate} \
                ${reducedPluginsTemplate} \
                ${userSettingsTemplate} \
                ${reducedStateTemplate} \
                ${reducedCliTemplate} \
                ${reducedHubTemplate}
              check "$HOME/.gemini/antigravity-cli/settings.json" 'has("toolPermission")' false
              check "$HOME/.gemini/antigravity-cli/settings.json" '.agentMode' '"auto"'
              check "$HOME/.config/Antigravity/app_storage.json" 'has("autoCheckForUpdates")' false

              # 4c. Switching xdgConfigHome preserves unrelated roots and still prunes keys when returning.
              seed xdg-switch
              xdg1="$HOME/xdg1"
              xdg2="$HOME/xdg2"
              ${lib.getExe applyConfig} \
                ${mcpTemplate} \
                ${hooksTemplate} \
                ${pluginsTemplate} \
                ${userSettingsTemplate} \
                ${stateTemplate} \
                ${cliSettingsTemplate} \
                ${hubStorageTemplate} \
                "$xdg1"
              put ${liveHubStorage} "$xdg2/Antigravity/app_storage.json"
              ${lib.getExe applyConfig} \
                ${reducedMcpTemplate} \
                ${reducedHooksTemplate} \
                ${reducedPluginsTemplate} \
                ${userSettingsTemplate} \
                ${reducedStateTemplate} \
                ${reducedCliTemplate} \
                ${reducedHubTemplate} \
                "$xdg2"
              check "$xdg2/Antigravity/app_storage.json" '.autoCheckForUpdates' '"true"'
              check "$xdg2/Antigravity/app_storage.json" '.runInBackground' '"false"'
              ${lib.getExe applyConfig} \
                ${reducedMcpTemplate} \
                ${reducedHooksTemplate} \
                ${reducedPluginsTemplate} \
                ${userSettingsTemplate} \
                ${reducedStateTemplate} \
                ${reducedCliTemplate} \
                ${reducedHubTemplate} \
                "$xdg1"
              check "$xdg1/Antigravity/app_storage.json" 'has("autoCheckForUpdates")' false
              check "$xdg2/Antigravity/app_storage.json" '.autoCheckForUpdates' '"true"'
              check "$HOME/.gemini/config/.nix-managed.json" '.hubStorageByTarget' '{}'

              # 5. Corrupt .nix-managed.json fails --check and apply before touching live files.
              seed corrupt-state
              put ${liveConfig} "$HOME/.gemini/config/config.json"
              printf 'not json' >"$HOME/.gemini/config/.nix-managed.json"
              if ${lib.getExe applyConfig} --check "" "" "" "" "" ${cliSettingsTemplate} ${hubStorageTemplate}; then
                echo "FAIL: --check accepted corrupt .nix-managed.json" >&2
                exit 1
              fi
              if apply; then
                echo "FAIL: corrupt .nix-managed.json accepted" >&2
                exit 1
              fi
              jq '. + { hubStorageByTarget: 123 }' ${stateTemplate} >"$HOME/.gemini/config/.nix-managed.json"
              if ${lib.getExe applyConfig} --check "" "" "" "" "" ${cliSettingsTemplate} ${hubStorageTemplate}; then
                echo "FAIL: --check accepted non-object hubStorageByTarget" >&2
                exit 1
              fi
              jq '. + { hubStorageByTarget: { "/tmp/a": [123] } }' ${stateTemplate} >"$HOME/.gemini/config/.nix-managed.json"
              if ${lib.getExe applyConfig} --check "" "" "" "" "" ${cliSettingsTemplate} ${hubStorageTemplate}; then
                echo "FAIL: --check accepted non-string element in hubStorageByTarget" >&2
                exit 1
              fi
              cmp ${liveConfig} "$HOME/.gemini/config/config.json"

              # 6. Non-object live files fail --check and apply before replacing earlier staged files.
              seed non-object-live
              put ${liveMcp} "$HOME/.gemini/config/mcp_config.json"
              printf '[]' >"$HOME/.gemini/config/config.json"
              if ${lib.getExe applyConfig} --check "" "" "" "" "" ${cliSettingsTemplate} ${hubStorageTemplate}; then
                echo "FAIL: --check accepted array config.json" >&2
                exit 1
              fi
              if apply; then
                echo "FAIL: array config.json accepted" >&2
                exit 1
              fi
              cmp ${liveMcp} "$HOME/.gemini/config/mcp_config.json"
              [ "$(cat "$HOME/.gemini/config/config.json")" = "[]" ]

              seed non-object-hub
              put ${liveConfig} "$HOME/.gemini/config/config.json"
              mkdir -p "$HOME/.config/Antigravity"
              printf '[]' >"$HOME/.config/Antigravity/app_storage.json"
              if ${lib.getExe applyConfig} --check "" "" "" "" "" "" ${hubStorageTemplate}; then
                echo "FAIL: --check accepted array app_storage.json" >&2
                exit 1
              fi
              if apply; then
                echo "FAIL: array app_storage.json accepted" >&2
                exit 1
              fi
              cmp ${liveConfig} "$HOME/.gemini/config/config.json"
              [ "$(cat "$HOME/.config/Antigravity/app_storage.json")" = "[]" ]

              echo "ok: antigravity-apply-config contract" >$out
            '';

        "antigravity-cli/binary-patches" =
          let
            unpatched = inputs.llm-agents.packages.${system}.antigravity-cli;
            gravityFallsFlake = inputs."gravityfalls";
            gravityFalls = gravityFallsFlake.packages.${system}.default;
            patched = binaryPatches.patchAgy {
              inherit pkgs;
              gravityFalls = gravityFallsFlake;
              package = unpatched;
              patches = binaryPatches.patchSets;
            };
            patchedOverrides = binaryPatches.patchAgy {
              inherit pkgs;
              gravityFalls = gravityFallsFlake;
              package = unpatched;
              patches = [
                "native_memory"
                "config_ask"
                "remote_plugin_sync"
              ];
              nativeMemory = "force-enable";
              configAsk = "force-disable";
              remotePluginSync = "force-disable";
            };
            customTemplates = pkgs.runCommandLocal "custom-agy-templates" { } ''
              mkdir -p "$out/builtin_agents" "$out/fragments"
              printf '{{gfs:include custom.md}}\n' >"$out/builtin_agents/custom.tmpl.in"
              printf 'custom\n' >"$out/fragments/custom.md"
            '';
            wrappedDefault = gravityFallsFlake.lib.patchAgy {
              inherit pkgs;
              package = unpatched;
              patches = [ "raw_prompts" ];
            };
            wrappedCustom = gravityFallsFlake.lib.patchAgy {
              inherit pkgs;
              package = unpatched;
              patches = [ "raw_prompts" ];
              templatesDir = customTemplates;
            };
          in
          pkgs.runCommandLocal "antigravity-cli-binary-patches"
            {
              passthru.runtimeCheck = true;
              nativeBuildInputs = [
                pkgs.jq
                pkgs.python3
              ];
            }
            ''
              set -euo pipefail
              fail() { echo "FAIL: $*" >&2; exit 1; }
              manifest=${patched}/share/antigravity-cli/agy.patch.json
              unpatched_elf=${unpatched}/bin/.agy-wrapped
              patched_elf=${patched}/bin/.agy-wrapped
              patched_overrides_elf=${patchedOverrides}/bin/.agy-wrapped
              for elf in "$unpatched_elf" "$patched_elf" "$patched_overrides_elf"; do
                [ -x "$elf" ] || fail "missing executable ELF $elf"
              done

              [ "$(jq -r .discovery "$manifest")" = "dynamic" ] || fail "expected dynamic discovery"
              [ "$(jq -r '.patches | join(",")' "$manifest")" = ${lib.escapeShellArg (lib.concatStringsSep "," binaryPatches.patchSets)} ] || fail "manifest patch sets"
              [ "$(jq -r '.discovered.dev_mode.dev_mode_offset' "$manifest")" != "null" ] || fail "missing dev_mode_offset"
              [ "$(jq -r '.discovered.dev_mode.ls_hook' "$manifest")" = "$(jq -r '.discovered.telemetry.ls_hook' "$manifest")" ] \
                || fail "dev_mode and telemetry ls_hook mismatch"
              [ "$(jq -r .input_sha256 "$manifest")" = "$(sha256sum "$unpatched_elf" | cut -d' ' -f1)" ] \
                || fail "input checksum"
              [ "$(jq -r .output_sha256 "$manifest")" = "$(sha256sum "$patched_elf" | cut -d' ' -f1)" ] \
                || fail "output checksum"
              ! grep -q ${lib.escapeShellArg (builtins.unsafeDiscardStringContext (toString unpatched))} "$manifest" \
                || fail "manifest references the unpatched package"

              # The binaries differ in exactly the bytes the manifest's edits change.
              expected=$(jq '[.edits[] | . as $e | [range(0; $e.orig | length; 2) | select($e.orig[.:.+2] != $e.new[.:.+2])] | length] | add' "$manifest")
              actual=$(cmp -l "$unpatched_elf" "$patched_elf" | wc -l || true)
              [ "$actual" -eq "$expected" ] || fail "$actual bytes differ, manifest edits change $expected"

              # static_prompts routes every listed pure-static PromptSection.Content through
              # TemplateSource{}, hooks loadEmbeddedTemplate into the cave, and script_guard replaces CheckScriptGuard.
              python3 -I -c '
              import json, pathlib, struct, sys
              m = json.loads(pathlib.Path(sys.argv[1]).read_text())
              unpatched_b = pathlib.Path(sys.argv[2]).read_bytes()
              patched_b = pathlib.Path(sys.argv[3]).read_bytes()
              edits_by_va = {e["vaddr"]: int(e["offset"], 16) for e in m["edits"]}

              def lea_target(buf, off, va, prefix):
                  assert buf[off : off + 3] == prefix, (hex(off), buf[off : off + 3].hex())
                  return va + 7 + struct.unpack_from("<i", buf, off + 3)[0]

              sp = m["discovered"]["static_prompts"]
              template_source_itab = int(sp["template_source_itab"], 16)
              template_source_zero = int(sp["template_source_zero"], 16)
              for entry in sp["entries"]:
                  va = int(entry["content_vaddr"], 16)
                  off = edits_by_va[entry["content_vaddr"]]
                  static_addr = int(entry["static_addr"], 16)
                  assert lea_target(patched_b, off, va, b"\x48\x8d\x05") == template_source_itab, entry["name"]
                  assert lea_target(patched_b, off + 7, va + 7, b"\x48\x8d\x1d") == template_source_zero, entry["name"]
                  assert patched_b[off + 14] == 0xC3, entry["name"]
                  assert lea_target(unpatched_b, off + 7, va + 7, b"\x48\x8d\x1d") == static_addr, entry["name"]

              hook_va = int(sp["embed_read_hook"], 16)
              hook_off = edits_by_va[sp["embed_read_hook"]]
              assert patched_b[hook_off] == 0xE9
              cave_target = hook_va + 5 + struct.unpack_from("<i", patched_b, hook_off + 1)[0]
              cave_lo, cave_hi = (int(x, 16) for x in m["discovered"]["cave"])
              assert cave_lo <= cave_target < cave_hi, hex(cave_target)

              tj_va = m["discovered"]["script_guard"]["check_script_guard_call"]
              tj_off = edits_by_va[tj_va]
              assert patched_b[tj_off : tj_off + 5] == b"\x31\xc0\x0f\x1f\x00", patched_b[tj_off : tj_off + 5].hex()

              # raw_prompts bypasses detectTemplateDir skip and hooks ResolveContent, GetSystemPromptStringWithData,
              # teamwork.buildAgentItemWithDefaultTier, and owl/common.BuildAgent into the cave.
              rp = m["discovered"]["raw_prompts"]
              gate_off = edits_by_va[rp["new_template_provider_gate"]]
              assert unpatched_b[gate_off : gate_off + 3] == b"\x80\x38\x00", unpatched_b[gate_off : gate_off + 3].hex()
              assert patched_b[gate_off : gate_off + 3] == b"\xc6\x00\x01", patched_b[gate_off : gate_off + 3].hex()
              for hook_key in (
                  "resolve_raw_hook",
                  "resolve_post_load_hook",
                  "subdir_switch_hook",
                  "teamwork_agent_hook",
                  "owl_agent_hook",
              ):
                  h_va = int(rp[hook_key], 16)
                  h_off = edits_by_va[rp[hook_key]]
                  assert patched_b[h_off] == 0xE9, hook_key
                  target = h_va + 5 + struct.unpack_from("<i", patched_b, h_off + 1)[0]
                  assert cave_lo <= target < cave_hi, (hook_key, hex(target))

              # risk_monitors bypasses jetski.getMendelConfig in jetski.getMonitorsConfig.
              assert m["config"]["risk_monitors"] == "disable", m["config"]
              rm_branch_off = edits_by_va[m["discovered"]["risk_monitors"]["get_monitors_config_branch"]]
              assert unpatched_b[rm_branch_off] == 0x74, hex(unpatched_b[rm_branch_off])
              assert patched_b[rm_branch_off] == 0xEB, hex(patched_b[rm_branch_off])

              # hooks discovers prehooks/posthooks constructors with upstream steer_framing.
              hk = m["discovered"]["hooks"]
              hook_keys = {h["key"] for h in hk["registered_hooks"]}
              assert {"content_filter_check", "ambient_memory"} <= hook_keys, sorted(hook_keys)
              assert m["config"]["hooks"]["steer_framing"] == "upstream", m["config"]["hooks"]

              # builtins ungates all Mendel-gated built-in skills and plugins (both
              # map-registered gate clears in builtin.init and direct RegisterGated calls).
              bi = m["discovered"]["builtins"]
              skill_names = {s["name"] for s in bi["skills"]}
              assert {"native_swarm", "swarm"} <= skill_names, sorted(skill_names)
              assert bi["agent_predicates"], "expected discovered agent_predicates"
              assert bi["teamwork_agents"], "expected discovered teamwork_agents"
              assert bi["mixin_sections"], "expected discovered mixin_sections"
              assert bi["ungated_skill_calls"], "expected ungated_skill_calls"
              reg_va = int(bi["builtin_register"], 16)
              edits_list = m["edits"]
              edit_idx_by_va = {e["vaddr"]: i for i, e in enumerate(edits_list)}
              ungated_addrs = {int(v, 16) for v in bi["ungated_skill_calls"]}
              sorted_ungated_addrs = sorted(ungated_addrs)
              seen_direct = 0
              seen_map = 0
              for va_str in bi["ungated_skill_calls"]:
                  u_va = int(va_str, 16)
                  u_off = edits_by_va[va_str]
                  if patched_b[u_off] == 0xE8:
                      target = u_va + 5 + struct.unpack_from("<i", patched_b, u_off + 1)[0]
                      assert target == reg_va, (va_str, hex(target), hex(reg_va))
                      seen_direct += 1
                  else:
                      assert unpatched_b[u_off : u_off + 4] == b"\x48\xc7\x40\x10", (
                          va_str,
                          unpatched_b[u_off : u_off + 8].hex(),
                      )
                      assert int.from_bytes(unpatched_b[u_off + 4 : u_off + 8], "little") > 0, va_str
                      assert patched_b[u_off : u_off + 8] == b"\x48\xc7\x40\x10\x00\x00\x00\x00", (
                          va_str,
                          patched_b[u_off : u_off + 8].hex(),
                      )
                      ptr_edit = edits_list[edit_idx_by_va[va_str] + 1]
                      ptr_va = int(ptr_edit["vaddr"], 16)
                      ptr_off = int(ptr_edit["offset"], 16)
                      ptr_len = len(ptr_edit["orig"]) // 2
                      next_addrs = [v for v in sorted_ungated_addrs if v > u_va]
                      if next_addrs:
                          assert ptr_va < next_addrs[0], (va_str, ptr_edit)
                      # Observed len->ptr gap in builtin.init is 0x37..0x50 bytes.
                      assert 0 < ptr_va - u_va <= 0x60, (va_str, ptr_edit)
                      assert ptr_va not in ungated_addrs, ptr_edit
                      assert ptr_len >= 8, ptr_edit
                      assert unpatched_b[ptr_off : ptr_off + ptr_len] != patched_b[ptr_off : ptr_off + ptr_len], ptr_edit
                      assert unpatched_b[ptr_off : ptr_off + 2] in (b"\x48\x8d", b"\x4c\x8d"), (
                          ptr_edit,
                          unpatched_b[ptr_off : ptr_off + 4].hex(),
                      )
                      assert patched_b[ptr_off : ptr_off + 8] == b"\x48\xc7\x40\x08\x00\x00\x00\x00", ptr_edit
                      seen_map += 1
              assert seen_direct >= 1 and seen_map >= 1, (seen_direct, seen_map)

              # internal_url_policy disables InternalURLPolicyDeniedHost, InternalURLPolicyHosts, InternalURLPolicyDenialInText, and ApplyInternalURLPolicy.
              iup = m["discovered"]["internal_url_policy"]
              assert m["config"]["internal_url_policy"] == "disable", m["config"]
              for fn_key in ("denied_host_fn", "policy_hosts_fn", "denial_in_text_fn"):
                  f_off = edits_by_va[iup[fn_key]]
                  assert patched_b[f_off : f_off + 7] == b"\x31\xc0\x31\xdb\x31\xc9\xc3", fn_key
              ab_off = edits_by_va[iup["apply_policy_branch"]]
              assert patched_b[ab_off : ab_off + 5] == b"\x0f\x1f\x44\x00\x00", patched_b[ab_off : ab_off + 5].hex()

              # template_overrides routes TEMPLATE_DATA_DIR ahead of server model prompt sections and Mendel overrides (local-first).
              to = m["discovered"]["template_overrides"]
              assert m["config"]["template_overrides"] == "local-first", m["config"]
              for hook_key in ("resolve_local_first_hook", "resolve_post_load_hook"):
                  h_va = int(to[hook_key], 16)
                  h_off = edits_by_va[to[hook_key]]
                  assert patched_b[h_off] == 0xE9, hook_key
                  target = h_va + 5 + struct.unpack_from("<i", patched_b, h_off + 1)[0]
                  assert cave_lo <= target < cave_hi, (hook_key, hex(target))

              # browser_local_network allows loopback/LAN URLs and guestPolicyProxy port-denylist dials.
              bln = m["discovered"]["browser_local_network"]
              assert m["config"]["browser_local_network"] == "allow", m["config"]
              lnb_off = edits_by_va[bln["local_network_blocked_fn"]]
              assert patched_b[lnb_off : lnb_off + 7] == b"\x31\xc0\x31\xdb\x31\xc9\xc3", "local_network_blocked_fn"
              for fn_key in ("local_port_denylist_check_url_fn", "local_port_denylist_check_addr_port_fn"):
                  f_off = edits_by_va[bln[fn_key]]
                  assert patched_b[f_off : f_off + 5] == b"\x31\xc0\x31\xdb\xc3", fn_key

              # native_memory keeps upstream behavior (identity check across both sites).
              nm = m["discovered"]["native_memory"]
              assert m["config"]["native_memory"] == "upstream", m["config"]
              for fn_key, nbytes in (
                  ("native_memory_status_fn", 7),
                  ("native_memory_available_fn", 3),
              ):
                  nm_off = edits_by_va[nm[fn_key]]
                  assert patched_b[nm_off : nm_off + nbytes] == unpatched_b[nm_off : nm_off + nbytes], fn_key

              # config_ask keeps upstream behavior (identity checks across all 9 inlined SettingsModel sites).
              ca = m["discovered"]["config_ask"]
              assert m["config"]["config_ask"] == "upstream", m["config"]
              assert len(ca["sites"]) == 9, ca["sites"]
              edit_by_va = {e["vaddr"]: e for e in m["edits"]}
              for site in ca["sites"]:
                  for va_key in ("nil_fallback_vaddr", "call_vaddr"):
                      edit = edit_by_va[site[va_key]]
                      assert edit["orig"] == edit["new"], (site["func"], va_key, edit)
                      off = int(edit["offset"], 16)
                      nbytes = len(edit["orig"]) // 2
                      assert patched_b[off : off + nbytes] == unpatched_b[off : off + nbytes], (site["func"], va_key)

              # remote_plugin_sync keeps upstream behavior (identity check on remotePluginSyncEnabled).
              rps = m["discovered"]["remote_plugin_sync"]
              assert m["config"]["remote_plugin_sync"] == "upstream", m["config"]
              rps_off = edits_by_va[rps["remote_plugin_sync_enabled_fn"]]
              assert patched_b[rps_off : rps_off + 3] == unpatched_b[rps_off : rps_off + 3], "remote_plugin_sync_enabled_fn"

              # gomaxprocs bypasses setUpGoMaxProcs 4-thread clamping.
              gp = m["discovered"]["gomaxprocs"]
              assert m["config"]["gomaxprocs"] == "uncapped", m["config"]
              gp_off = edits_by_va[gp["setup_gomaxprocs_fn"]]
              assert patched_b[gp_off : gp_off + 3] == b"\xc3\x90\x90", "setup_gomaxprocs_fn"
              ' "$manifest" "$unpatched_elf" "$patched_elf" || fail "binary patch manifest check"

              # Explicit overrides for native_memory, config_ask, and remote_plugin_sync emit inline edits without a cave.
              python3 -I -c '
              import json, pathlib, sys
              m = json.loads(pathlib.Path(sys.argv[1]).read_text())
              patched_b = pathlib.Path(sys.argv[2]).read_bytes()
              unpatched_b = pathlib.Path(sys.argv[3]).read_bytes()
              edit_by_va = {e["vaddr"]: e for e in m["edits"]}
              edits_by_va = {va: int(e["offset"], 16) for va, e in edit_by_va.items()}
              assert "cave" not in m["discovered"], m["discovered"]
              assert m["config"]["native_memory"] == "force-enable", m["config"]
              assert m["config"]["config_ask"] == "force-disable", m["config"]
              assert m["config"]["remote_plugin_sync"] == "force-disable", m["config"]
              nm = m["discovered"]["native_memory"]
              st_off = edits_by_va[nm["native_memory_status_fn"]]
              assert patched_b[st_off : st_off + 7] == b"\xb0\x01\xb3\x01\x30\xc9\xc3", patched_b[st_off : st_off + 7].hex()
              av_off = edits_by_va[nm["native_memory_available_fn"]]
              assert patched_b[av_off : av_off + 3] == b"\xb0\x01\xc3", patched_b[av_off : av_off + 3].hex()
              ca = m["discovered"]["config_ask"]
              assert len(ca["sites"]) == 9, ca["sites"]
              for site in ca["sites"]:
                  nil_edit = edit_by_va[site["nil_fallback_vaddr"]]
                  assert nil_edit["orig"] == nil_edit["new"], (site["func"], nil_edit)
                  nil_off = int(nil_edit["offset"], 16)
                  nil_len = len(nil_edit["orig"]) // 2
                  assert patched_b[nil_off : nil_off + nil_len] == unpatched_b[nil_off : nil_off + nil_len], site["func"]
                  call_edit = edit_by_va[site["call_vaddr"]]
                  call_off = int(call_edit["offset"], 16)
                  call_new = bytes.fromhex(call_edit["new"])
                  assert call_new in (b"\x31\xc0", b"\x31\xc0\x90"), (site["func"], call_new.hex())
                  assert patched_b[call_off : call_off + len(call_new)] == call_new, site["func"]
              rps_off = edits_by_va[m["discovered"]["remote_plugin_sync"]["remote_plugin_sync_enabled_fn"]]
              assert patched_b[rps_off : rps_off + 3] == b"\x31\xc0\xc3", patched_b[rps_off : rps_off + 3].hex()
              ' ${patchedOverrides}/share/antigravity-cli/agy.patch.json "$patched_overrides_elf" "$unpatched_elf" || fail "override binary patch check"

              # extract-templates exports embed.FS, static_section, proto_section, protocol_section,
              # built-in agents, built-in assets, raw sections, and voice mixed-tape prompts.
              ${lib.getExe gravityFalls} agy extract-templates "$unpatched_elf" "$TMPDIR/extracted" >"$TMPDIR/extract.json"
              [ "$(jq -r .count "$TMPDIR/extract.json")" -eq 188 ] || fail "extract-templates count mismatch"
              [ -s "$TMPDIR/extracted/system_prompts/Computer Use Instructions.tmpl" ] || fail "missing Computer Use Instructions.tmpl"
              [ -s "$TMPDIR/extracted/system_prompts/MCP Connection Troubleshooting.tmpl" ] || fail "missing MCP Connection Troubleshooting.tmpl"
              [ -s "$TMPDIR/extracted/extracted/browser_webview_identity.tmpl" ] || fail "missing browser_webview_identity.tmpl"
              [ -s "$TMPDIR/extracted/extracted/image_generator_instructions.tmpl" ] || fail "missing image_generator_instructions.tmpl"
              [ -s "$TMPDIR/extracted/extracted/audio_generator_instructions.tmpl" ] || fail "missing audio_generator_instructions.tmpl"
              [ -s "$TMPDIR/extracted/extracted/plan_execute_protocol.plan.tmpl" ] || fail "missing plan_execute_protocol.plan.tmpl"
              [ -s "$TMPDIR/extracted/builtin_agents/explorer.tmpl" ] || fail "missing builtin_agents/explorer.tmpl"
              [ -s "$TMPDIR/extracted/builtin_assets/assets/shared/skills/memory/SKILL.md" ] || fail "missing memory/SKILL.md"
              [ -s "$TMPDIR/extracted/builtin_assets/assets/shared/skills/native_swarm/SKILL.md" ] || fail "missing native_swarm/SKILL.md"
              [ -s "$TMPDIR/extracted/builtin_assets/assets/shared/skills/native_swarm_coordination/SKILL.md" ] || fail "missing native_swarm_coordination/SKILL.md"
              [ -s "$TMPDIR/extracted/builtin_assets/assets/shared/skills/native_swarm_sizing/SKILL.md" ] || fail "missing native_swarm_sizing/SKILL.md"
              [ -s "$TMPDIR/extracted/raw_sections/model_overrides/MODEL_PLACEHOLDER_M525/guidelines.tmpl" ] || fail "missing MODEL_PLACEHOLDER_M525/guidelines.tmpl"
              [ -s "$TMPDIR/extracted/raw_sections/model_overrides/base/work_efficiently.tmpl" ] || fail "missing base/work_efficiently.tmpl"
              [ -s "$TMPDIR/extracted/voice/mixed_tape_prompts/voice/voice_system_instruction.tmpl" ] || fail "missing voice_system_instruction.tmpl"

              # Every installed prompt must be reproducible from the editable checkout alone.
              ${lib.getExe gravityFalls} agy render-templates ${./templates} "$TMPDIR/from-checkout" >/dev/null
              diff -qr "$TMPDIR/from-checkout" ${defaultTemplatesDir} || fail "installed templates differ from local render"

              # Compare runtime names in both directions, including assets whose real extension is .md.
              (cd "$TMPDIR/extracted" && find . -type f | sort) >"$TMPDIR/expected-names"
              (cd ${defaultTemplatesDir} && find . -type f | sort) >"$TMPDIR/rendered-names"
              diff -u "$TMPDIR/expected-names" "$TMPDIR/rendered-names" || fail "rendered template inventory"

              # gravityfalls.lib.patchAgy defaults TEMPLATE_DATA_DIR to shipped templates and allows overrides.
              grep -Fq 'if [ -z "''${TEMPLATE_DATA_DIR:-}" ]; then' ${wrappedDefault}/bin/agy \
                || fail "wrappedDefault missing TEMPLATE_DATA_DIR guard"
              grep -Fq "export TEMPLATE_DATA_DIR='${
                gravityFallsFlake.packages.${system}.templates
              }'" ${wrappedDefault}/bin/agy \
                || fail "wrappedDefault missing shipped default templates"
              grep -Fq "${wrappedDefault}/libexec/agy-upstream" ${wrappedDefault}/bin/agy \
                || fail "wrappedDefault missing agy-upstream exec target"
              grep -Fq "export AGY_CLI_DISABLE_AUTO_UPDATE='true'" ${wrappedDefault}/libexec/agy-upstream \
                || fail "wrappedDefault missing preserved AGY_CLI_DISABLE_AUTO_UPDATE"
              grep -Fq "${wrappedDefault}/libexec/agy" ${wrappedDefault}/libexec/agy-upstream \
                || fail "wrappedDefault agy-upstream missing patched ELF target"
              grep -Fq 'if [ -z "''${TEMPLATE_DATA_DIR:-}" ]; then' ${wrappedCustom}/bin/agy \
                || fail "wrappedCustom missing TEMPLATE_DATA_DIR guard"
              grep -Fq "export TEMPLATE_DATA_DIR='${wrappedCustom.templatesDir}'" ${wrappedCustom}/bin/agy \
                || fail "wrappedCustom missing customTemplates override"
              grep -Fq "export AGY_CLI_DISABLE_AUTO_UPDATE='true'" ${wrappedCustom}/libexec/agy-upstream \
                || fail "wrappedCustom missing preserved AGY_CLI_DISABLE_AUTO_UPDATE"
              grep -Fq "${wrappedCustom}/libexec/agy" ${wrappedCustom}/libexec/agy-upstream \
                || fail "wrappedCustom agy-upstream missing patched ELF target"
              printf 'custom\n' | cmp - "${wrappedCustom.templatesDir}/builtin_agents/custom.tmpl" || fail "custom fragment render"
              HOME="$TMPDIR" ${wrappedDefault}/bin/agy --help 2>&1 | grep 'Usage of agy' || fail "wrappedDefault --help"

              # Standalone dev_mode and telemetry subsets share ls_hook cleanly.
              ${lib.getExe gravityFalls} agy patch "$unpatched_elf" "$TMPDIR/dev-mode-only" --patches dev_mode --dev-mode force-enable >/dev/null
              [ "$(jq -r '.discovered | has("dev_mode") and (has("telemetry") | not)' "$TMPDIR/dev-mode-only.patch.json")" = "true" ] \
                || fail "standalone dev_mode manifest"
              ${lib.getExe gravityFalls} agy patch "$unpatched_elf" "$TMPDIR/telemetry-only" --patches telemetry --telemetry force-disable >/dev/null
              [ "$(jq -r '.discovered | has("telemetry") and (has("dev_mode") | not)' "$TMPDIR/telemetry-only.patch.json")" = "true" ] \
                || fail "standalone telemetry manifest"
              rm -f "$TMPDIR/dev-mode-only" "$TMPDIR/dev-mode-only.patch.json" "$TMPDIR/telemetry-only" "$TMPDIR/telemetry-only.patch.json"

              # Disabling map-registered/direct skills, hooks, agents, and sections succeeds without a cave.
              ${lib.getExe gravityFalls} agy patch "$unpatched_elf" "$TMPDIR/disable-overrides" \
                --patches hooks,builtins \
                --disable-hooks content_filter_check \
                --disable-skills native_swarm,swarm \
                --disable-agents research,explorer \
                --disable-sections cli_overrides >/dev/null
              [ "$(jq -r '(.discovered | has("cave") | not) and (.discovered.hooks.disabled_constructors | length == 1) and (.discovered.builtins.disabled_skill_calls | length == 2) and (.discovered.builtins.disabled_agent_sites | length >= 2) and (.discovered.builtins.disabled_section_sites | length == 1)' "$TMPDIR/disable-overrides.patch.json")" = "true" ] \
                || fail "hooks/builtins disable overrides manifest"
              rm -f "$TMPDIR/disable-overrides" "$TMPDIR/disable-overrides.patch.json"

              # Forcing native_swarm_variant succeeds without a cave (in-place stubs on rel_path + tool).
              ${lib.getExe gravityFalls} agy patch "$unpatched_elf" "$TMPDIR/nsv-coord" \
                --patches builtins \
                --native-swarm-variant coordination >/dev/null
              [ "$(jq -r '(.discovered | has("cave") | not) and (.config.builtins.native_swarm_variant == "coordination") and (.edits | length == 2) and ((.discovered.builtins.native_swarm_variants | map(.name) | sort) == ["coordination", "sizing"])' "$TMPDIR/nsv-coord.patch.json")" = "true" ] \
                || fail "native_swarm_variant coordination manifest"
              rm -f "$TMPDIR/nsv-coord" "$TMPDIR/nsv-coord.patch.json"

              # Static inspection succeeds cleanly on unpatched agy.
              ${lib.getExe gravityFalls} agy inspect "$unpatched_elf" --json >"$TMPDIR/inspect.json"
              [ "$(jq -r '(.discovery_probes.all_ok == true) and ((.embed_fs_tables | length) >= 9) and ((.embed_fs_tables | map(.entries | length) | add) >= 159) and (.registered_hooks | length >= 43) and (.registered_builtins | length >= 17)' "$TMPDIR/inspect.json")" = "true" ] \
                || fail "agy inspect check"
              rm -f "$TMPDIR/inspect.json"

              # Fail-closed negative checks: invalid ELF, mutated site, repatched binary, and unknown set all fail without writing output.
              printf 'not-an-elf' >"$TMPDIR/bad-elf"
              if ${lib.getExe gravityFalls} agy patch "$TMPDIR/bad-elf" "$TMPDIR/bad-out" 2>"$TMPDIR/bad.err"; then
                fail "patched a non-ELF input"
              fi
              [ ! -e "$TMPDIR/bad-out" ] || fail "wrote output for a non-ELF input"

              cp "$unpatched_elf" "$TMPDIR/agy-mutated"
              chmod u+w "$TMPDIR/agy-mutated"
              gate_off=$(jq -r '.discovered.auto_update.update_gate as $v | .edits[] | select(.vaddr == $v) | .offset' "$manifest")
              printf '\x00' | dd of="$TMPDIR/agy-mutated" bs=1 seek="$((gate_off))" conv=notrunc status=none
              if ${lib.getExe gravityFalls} agy patch "$TMPDIR/agy-mutated" "$TMPDIR/mutated-out" --patches auto_update --auto-update force-disable 2>"$TMPDIR/mutated.err"; then
                fail "patched a mutated site"
              fi
              [ ! -e "$TMPDIR/mutated-out" ] || fail "wrote output for a mutated site"

              if ${lib.getExe gravityFalls} agy patch "$patched_elf" "$TMPDIR/repatch-out" 2>"$TMPDIR/repatch.err"; then
                fail "re-patched an already patched binary"
              fi
              [ ! -e "$TMPDIR/repatch-out" ] || fail "wrote output on repatch"

              if ${lib.getExe gravityFalls} agy patch "$unpatched_elf" "$TMPDIR/badset-out" --patches nonexistent 2>"$TMPDIR/badset.err"; then
                fail "accepted unknown patch set"
              fi
              grep -q 'unknown patch set' "$TMPDIR/badset.err" || fail "missing unknown patch set error message"
              [ ! -e "$TMPDIR/badset-out" ] || fail "wrote output for unknown patch set"
              rm -f "$TMPDIR/bad-elf" "$TMPDIR/agy-mutated"

              # Preserved upstream wrapper with wrapTemplates = false keeps AGY_CLI_DISABLE_AUTO_UPDATE='true'
              # and executes the patched ELF; the patched binary still starts.
              grep -Fq "export AGY_CLI_DISABLE_AUTO_UPDATE='true'" ${patched}/bin/agy \
                || fail "patched missing preserved AGY_CLI_DISABLE_AUTO_UPDATE"
              grep -Fq "$patched_elf" ${patched}/bin/agy \
                || fail "patched wrapper missing patched ELF target"
              HOME="$TMPDIR" ${patched}/bin/agy --help 2>&1 | grep 'Usage of agy' || fail "agy --help"

              # Offline print mode, signed out: the unpatched binary reaches the updater (which skips a
              # read-only store directory) and fails to flush Clearcut telemetry at exit; the patched
              # ELF does neither; wrappedDefault (autoUpdate = "upstream") keeps auto-update disabled
              # via the preserved upstream wrapper. Each run lasts until its timeout, so they run
              # side by side, each with its own home and log.
              run_print() {
                mkdir -p "$TMPDIR/home-$2"
                HOME="$TMPDIR/home-$2" timeout 25 "$1" -p hi --log-file "$TMPDIR/$2.log" </dev/null >/dev/null 2>&1 || true
              }
              run_print "$unpatched_elf" unpatched &
              run_print "$patched_elf" patched &
              run_print ${wrappedDefault}/bin/agy wrapped-default &
              wait
              grep -q -E 'Spawned background update process|is not fully accessible.*skipping update' "$TMPDIR/unpatched.log" \
                || fail "unpatched: updater not reached (test is blind)"
              grep -q 'telemetry client' "$TMPDIR/unpatched.log" || fail "unpatched: no telemetry flush (test is blind)"
              grep -q 'Auto-update disabled' "$TMPDIR/patched.log" || fail "patched: updater not disabled"
              ! grep -q -E 'Spawned background update process|is not fully accessible.*skipping update' "$TMPDIR/patched.log" \
                || fail "patched: updater reached"
              ! grep -q 'telemetry client' "$TMPDIR/patched.log" || fail "patched: telemetry client active"
              ! grep -q 'skipping empty or temp file' "$TMPDIR/patched.log" || fail "patched: file_watcher log line"
              grep -q 'Auto-update disabled' "$TMPDIR/wrapped-default.log" || fail "wrappedDefault: updater not disabled"
              ! grep -q -E 'Spawned background update process|is not fully accessible.*skipping update' "$TMPDIR/wrapped-default.log" \
                || fail "wrappedDefault: updater reached"

              echo "ok: agy binary patches ($expected bytes)" >$out
            '';

        # Sends one prompt through the wrapped CLI to a local stand-in for the Gemini API. A local
        # template that fails to load, with no server text to replace it, stops the conversation or
        # is silently skipped, and only a real prompt shows it.
        "antigravity-cli/prompt-templates" =
          let
            unpatched = inputs.llm-agents.packages.${system}.antigravity-cli;
            wrap =
              package:
              telemetry.wrapAgy {
                inherit
                  lib
                  pkgs
                  package
                  shell
                  scratchDir
                  ;
                templatesDir = markedTemplates;
              };
            wrapped = wrap (
              binaryPatches.patchAgy {
                inherit pkgs;
                gravityFalls = inputs.gravityfalls;
                package = unpatched;
                patches = binaryPatches.patchSets;
              }
            );
            markedTemplates = pkgs.runCommandLocal "marked-agy-templates" { } ''
              cp -r ${defaultTemplatesDir} "$out"
              chmod -R u+w "$out"
              for template in "$out"/system_prompts/*.tmpl; do
                printf '\n@@template:%s@@\n' "$(basename "$template" .tmpl)" >>"$template"
              done
            '';
            fakeGemini = pkgs.writeText "fake-gemini.py" ''
              import http.server
              import json
              import pathlib
              import sys

              requests, port_file = map(pathlib.Path, sys.argv[1:])
              REPLY = {
                  "candidates": [
                      {
                          "content": {"role": "model", "parts": [{"text": "stub reply"}]},
                          "finishReason": "STOP",
                      }
                  ],
              }


              class Handler(http.server.BaseHTTPRequestHandler):
                  def do_POST(self):
                      body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                      with requests.open("a") as log:
                          log.write(json.dumps({"path": self.path, "body": body}) + "\n")
                      reply = f"data: {json.dumps(REPLY)}\r\n\r\n".encode()
                      self.send_response(200)
                      self.send_header("Content-Type", "text/event-stream")
                      self.send_header("Content-Length", str(len(reply)))
                      self.end_headers()
                      self.wfile.write(reply)


              server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
              port_file.with_suffix(".tmp").write_text(str(server.server_port))
              port_file.with_suffix(".tmp").rename(port_file)
              server.serve_forever()
            '';
          in
          pkgs.runCommandLocal "antigravity-cli-prompt-templates"
            {
              passthru.runtimeCheck = true;
              nativeBuildInputs = [
                pkgs.jq
                pkgs.python3
              ];
            }
            ''
              set -euo pipefail
              fail() { echo "FAIL: $*" >&2; exit 1; }

              prompt() {
                local agy="$1" dir="$TMPDIR/$2" server
                mkdir -p "$dir/home/.gemini/antigravity-cli" "$dir/workspace"
                printf '{"modelProvider":"gemini"}\n' >"$dir/home/.gemini/antigravity-cli/settings.json"
                : >"$dir/requests"
                python3 -I ${fakeGemini} "$dir/requests" "$dir/port" &
                server=$!
                for _ in $(seq 100); do
                  [ -e "$dir/port" ] && break
                  sleep 0.1
                done
                [ -e "$dir/port" ] || fail "$2: stand-in API did not start"
                (
                  cd "$dir/workspace"
                  HOME="$dir/home" GEMINI_API_KEY=stub \
                    GOOGLE_GEMINI_BASE_URL="http://127.0.0.1:$(cat "$dir/port")" \
                    timeout 60 "$agy" -p hi --log-file "$dir/log" </dev/null
                ) >"$dir/out" 2>&1 || { cat "$dir/out" >&2; fail "$2: prompt failed"; }
                kill "$server"
                grep -q 'stub reply' "$dir/out" || { cat "$dir/out" >&2; fail "$2: no reply"; }
                jq -r '.body.systemInstruction.parts[]?.text // empty' "$dir/requests" >"$dir/system-prompt"
                [ -s "$dir/system-prompt" ] || fail "$2: no system prompt sent"
              }

              # The unpatched CLI ignores TEMPLATE_DATA_DIR, so a marker proves that a patch works.
              prompt ${wrap unpatched}/bin/agy unpatched
              ! grep '@@template:' "$TMPDIR/unpatched/system-prompt" \
                || fail "unpatched: local templates already apply (test is blind)"

              prompt ${wrapped}/bin/agy patched
              # work_efficiently applies only with the template_overrides patch.
              for name in artifacts communication_style conversation_transcript guidelines \
                identity skills slash_commands work_efficiently; do
                grep -Fq "@@template:$name@@" "$TMPDIR/patched/system-prompt" \
                  || fail "patched: system prompt lacks the local $name template"
              done

              echo "ok: agy prompt templates" >$out
            '';

        "antigravity-cli/agentapi-shims" =
          pkgs.runCommandLocal "antigravity-cli-agentapi-shims" { passthru.runtimeCheck = true; }
            ''
              set -euo pipefail
              shims() { PATH="/nonexistent" ${lib.getExe agentapiShimsScript} "$@"; }
              target="$TMPDIR/bin/agy"
              mkdir -p "$TMPDIR/bin" "$TMPDIR/cli/bin" "$TMPDIR/hub"
              printf '#!/bin/sh\n' >"$target"
              chmod +x "$target"
              printf '#!/bin/sh\nexec "/nix/store/old/bin/agy" agentapi "$@"\n' >"$TMPDIR/cli/bin/agentapi"
              expected=$(printf '#!/bin/sh\nexec "%s" agentapi "$@"' "$target")

              # 1. A stale shim is rewritten, a missing bin/ is created, a missing app dir is skipped.
              shims "$TMPDIR/cli" "$target" "$TMPDIR/hub" "$target" "$TMPDIR/ide" "$target" >"$TMPDIR/out1"
              for dir in cli hub; do
                [ "$(cat "$TMPDIR/$dir/bin/agentapi")" = "$expected" ] || { echo "FAIL: $dir shim" >&2; exit 1; }
                [ -x "$TMPDIR/$dir/bin/agentapi" ] || { echo "FAIL: $dir shim not executable" >&2; exit 1; }
              done
              [ ! -e "$TMPDIR/ide" ] || { echo "FAIL: created a missing app dir" >&2; exit 1; }
              [ "$(wc -l <"$TMPDIR/out1")" -eq 2 ] || { echo "FAIL: expected 2 rewrites" >&2; exit 1; }

              # 2. A second run changes nothing and leaves no temp files.
              shims "$TMPDIR/cli" "$target" "$TMPDIR/hub" "$target" >"$TMPDIR/out2"
              [ ! -s "$TMPDIR/out2" ] || { echo "FAIL: second run rewrote a shim" >&2; exit 1; }
              [ -z "$(find "$TMPDIR/cli/bin" "$TMPDIR/hub/bin" -name '.agentapi.*')" ] || { echo "FAIL: temp file left" >&2; exit 1; }

              # 3. A non-executable target leaves the shim alone with a warning.
              shims "$TMPDIR/cli" "$TMPDIR/missing/agy" 2>"$TMPDIR/err3"
              grep -q 'not executable' "$TMPDIR/err3" || { echo "FAIL: no warning" >&2; exit 1; }
              [ "$(cat "$TMPDIR/cli/bin/agentapi")" = "$expected" ] || { echo "FAIL: shim changed" >&2; exit 1; }

              # 4. Targets that would break the double-quoted exec are refused, and odd argument counts fail.
              if shims "$TMPDIR/cli" '/x/"$(id)"' 2>/dev/null; then echo "FAIL: accepted unsafe target" >&2; exit 1; fi
              if shims "$TMPDIR/cli" 2>/dev/null; then echo "FAIL: accepted odd argument count" >&2; exit 1; fi

              echo "ok: antigravity-agentapi-shims contract" >$out
            '';

        "antigravity-cli/shell-wrapper" =
          pkgs.runCommandLocal "antigravity-cli-shell-wrapper" { passthru.runtimeCheck = true; }
            ''
              set -euo pipefail
              export HOME="$TMPDIR/home"
              export XDG_DATA_HOME="$TMPDIR/xdg"
              mkdir -p "$HOME" "$XDG_DATA_HOME"

              # 1. Nested PATH strips the wrapper dir (even with trailing slash) while keeping rm shim first,
              # and empty PATH still runs.
              got_path="$(PATH="${shell.antigravityBashWrapper}/bin/:${shell.rmShim}/bin:${pkgs.coreutils}/bin" \
                ${shell.antigravityBashWrapper}/bin/bash -c 'printf "%s" "$PATH"')"
              empty_path_out="$(PATH="" ${shell.antigravityBashWrapper}/bin/bash -c 'printf ok')"
              if [ "$empty_path_out" != "ok" ]; then
                echo "FAIL: empty PATH invocation returned '$empty_path_out'" >&2
                exit 1
              fi
              case ":$got_path:" in
                *":${shell.antigravityBashWrapper}/bin:"*)
                  echo "FAIL: wrapper dir remained in nested PATH: $got_path" >&2
                  exit 1
                  ;;
              esac
              case "$got_path" in
                "${shell.rmShim}/bin:"* | "${shell.rmShim}/bin") ;;
                *)
                  echo "FAIL: rm shim not first on PATH: $got_path" >&2
                  exit 1
                  ;;
              esac

              # 1b. Non--c long/multi-arg options work, -o errexit -c stays wrapped, and wrapper env does not leak.
              norc_out="$(PATH="${shell.antigravityBashWrapper}/bin:${pkgs.coreutils}/bin" \
                ${shell.antigravityBashWrapper}/bin/bash -norc /dev/stdin <<<'printf norc-ok')"
              if [ "$norc_out" != "norc-ok" ]; then
                echo "FAIL: -norc stdin returned '$norc_out'" >&2
                exit 1
              fi
              errexit_rm="$(PATH="${shell.antigravityBashWrapper}/bin:${shell.rmShim}/bin:${pkgs.coreutils}/bin" \
                ${shell.antigravityBashWrapper}/bin/bash -o errexit -c 'type -t rm')"
              if [ "$errexit_rm" != "function" ]; then
                echo "FAIL: -o errexit -c type -t rm returned '$errexit_rm'" >&2
                exit 1
              fi
              for cluster in "-euo pipefail -c" "-ceuo pipefail" "-Ooc extglob pipefail" "-o pipefail +xo posix -c"; do
                read -ra cluster_args <<<"$cluster"
                cluster_rm="$(PATH="${shell.antigravityBashWrapper}/bin:${shell.rmShim}/bin:${pkgs.coreutils}/bin" \
                  ${shell.antigravityBashWrapper}/bin/bash "''${cluster_args[@]}" 'type -t rm; shopt -qo pipefail')" || cluster_rm="status $?"
                if [ "$cluster_rm" != "function" ]; then
                  echo "FAIL: $cluster type -t rm returned '$cluster_rm'" >&2
                  exit 1
                fi
              done
              dash_arg_out="$(PATH="${shell.antigravityBashWrapper}/bin:${pkgs.coreutils}/bin" \
                ${shell.antigravityBashWrapper}/bin/bash -c 'printf "%s:%s:%s" "''${ANTIGRAVITY_WRAPPED_COMMAND-clean}" "$0" "$1"' arg0 -foo)"
              if [ "$dash_arg_out" != "clean:arg0:-foo" ]; then
                echo "FAIL: env/arg check returned '$dash_arg_out'" >&2
                exit 1
              fi

              # 1c. The managed ADC key path stays out of run_command; any other value passes through.
              managed_adc="$XDG_DATA_HOME/${(import ./_google-developer-knowledge.nix).relativePath}"
              for adc_case in "$managed_adc:UNSET" "/other/adc.json:/other/adc.json"; do
                adc_in="''${adc_case%:*}"
                adc_want="''${adc_case##*:}"
                adc_got="$(GOOGLE_APPLICATION_CREDENTIALS="$adc_in" \
                  PATH="${shell.antigravityBashWrapper}/bin:${pkgs.coreutils}/bin" \
                  ${shell.antigravityBashWrapper}/bin/bash -c 'printf "%s" "''${GOOGLE_APPLICATION_CREDENTIALS-UNSET}"')"
                if [ "$adc_got" != "$adc_want" ]; then
                  echo "FAIL: GOOGLE_APPLICATION_CREDENTIALS=$adc_in reached run_command as '$adc_got', want '$adc_want'" >&2
                  exit 1
                fi
              done

              # 2. ANTIGRAVITY_CONVERSATION_ID creates per-session TMPDIR under scratchDir.
              writable_scratch="$TMPDIR/writable-scratch"
              mkdir -p "$writable_scratch"
              fallback_tmp="$(TMPDIR="/nonexistent/scratch" \
                ANTIGRAVITY_CONVERSATION_ID="conv-123" \
                PATH="${shell.antigravityBashWrapper}/bin:${pkgs.coreutils}/bin" \
                ${shell.antigravityBashWrapper}/bin/bash -c 'printf "%s" "$TMPDIR"')"
              if [ "$fallback_tmp" != "/tmp" ]; then
                echo "FAIL: expected /tmp fallback, got '$fallback_tmp'" >&2
                exit 1
              fi

              wrapper_copy="$TMPDIR/bash-wrapper"
              sed "s|/nonexistent/agy-shell-check-missing|$writable_scratch|g" \
                "${shell.antigravityBashWrapper}/bin/bash" >"$wrapper_copy"
              chmod +x "$wrapper_copy"
              session_tmp="$(ANTIGRAVITY_CONVERSATION_ID="conv-123" \
                PATH="$TMPDIR:${pkgs.coreutils}/bin" \
                "$wrapper_copy" -c 'printf "%s" "$TMPDIR"')"
              if [ "$session_tmp" != "$writable_scratch/sessions/conv-123" ] || [ ! -d "$session_tmp" ]; then
                echo "FAIL: expected session TMPDIR under '$writable_scratch/sessions/conv-123', got '$session_tmp'" >&2
                exit 1
              fi

              # 3. Bare rm and command rm route through rip to the trash instead of unlinking permanently.
              work="$TMPDIR/work"
              mkdir -p "$work"
              touch "$work/a" "$work/b"
              mkdir "$work/c"
              touch "$work/c/f"
              PATH="${shell.antigravityBashWrapper}/bin:${shell.rmShim}/bin:$PATH" \
                ${shell.antigravityBashWrapper}/bin/bash -c "rm '$work/a' && command rm -f '$work/b' && rm -rf --one-file-system -- '$work/c'"
              if [ -e "$work/a" ] || [ -e "$work/b" ] || [ -e "$work/c" ]; then
                echo "FAIL: removed files still present in $work" >&2
                exit 1
              fi
              if [ ! -e "$XDG_DATA_HOME/Trash/files/a" ] || [ ! -e "$XDG_DATA_HOME/Trash/files/b" ] || [ ! -e "$XDG_DATA_HOME/Trash/files/c/f" ]; then
                echo "FAIL: trashed files missing in $XDG_DATA_HOME/Trash/files" >&2
                exit 1
              fi

              # 3b. rip's own modes stay out of reach: the shim rejects them and keeps the trash.
              for opt in --empty-trash -u -s --graveyard; do
                if ${shell.rmShim}/bin/rm "$opt" --force x 2>/dev/null; then
                  echo "FAIL: rm shim accepted $opt" >&2
                  exit 1
                fi
              done
              ${shell.rmShim}/bin/rm -f -- --empty-trash
              if [ ! -e "$XDG_DATA_HOME/Trash/files/a" ]; then
                echo "FAIL: trash emptied through the rm shim" >&2
                exit 1
              fi

              # 3c. rip keeps mount points, and with --one-file-system any operand holding one, on tmpfs fixtures.
              mkdir "$work/mounts"
              ${pkgs.util-linux}/bin/unshare --user --map-root-user --mount ${lib.getExe mountGuardFixture} "$work/mounts"

              # Keep config.flake.lib.agents.scratchDir forced during eval.
              [ -n "${scratchDir}" ]

              echo "ok: antigravity-cli shell wrapper" >$out
            '';

        "antigravity-cli/shell-wrapper-atuin" =
          pkgs.runCommandLocal "antigravity-cli-shell-wrapper-atuin" { passthru.runtimeCheck = true; }
            ''
              set -euo pipefail
              export HOME="$TMPDIR/home"
              mkdir -p "$HOME"
              export ATUIN_STUB_LOG="$TMPDIR/atuin.log"
              plain=${shell.antigravityBashWrapper}/bin/bash
              recording=${shellAtuin.antigravityBashWrapper}/bin/bash
              # Each wrapper strips only its own dir from PATH, so each runs with only its own dir on it.
              base_path="${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin:${pkgs.diffutils}/bin"
              export PATH="$base_path"

              # Runs bash arguments through both wrappers: status, stdout and stderr must match, and the
              # recording wrapper must log the expected end call ("" for none, "-" skips the comparison).
              expect() {
                local name="$1" want_end="$2"
                shift 2
                local plain_status=0 rec_status=0 plain_out rec_out
                plain_out="$(PATH="${shell.antigravityBashWrapper}/bin:$base_path" "$plain" "$@" 2>"$TMPDIR/plain.err")" || plain_status=$?
                : >"$ATUIN_STUB_LOG"
                rec_out="$(PATH="${shellAtuin.antigravityBashWrapper}/bin:$base_path" "$recording" "$@" 2>"$TMPDIR/rec.err")" || rec_status=$?
                if [ "$plain_status:$plain_out" != "$rec_status:$rec_out" ]; then
                  echo "FAIL: $name: plain $plain_status '$plain_out', recording $rec_status '$rec_out'" >&2
                  exit 1
                fi
                if ! cmp -s "$TMPDIR/plain.err" "$TMPDIR/rec.err"; then
                  echo "FAIL: $name: stderr differs" >&2
                  diff "$TMPDIR/plain.err" "$TMPDIR/rec.err" >&2 || true
                  exit 1
                fi
                local ends
                ends="$(grep '^history end' "$ATUIN_STUB_LOG" || true)"
                if [ "$want_end" = "-" ]; then return 0; fi
                if [ "$ends" != "''${want_end:+history end --exit $want_end stub-id}" ]; then
                  echo "FAIL: $name: end calls '$ends', want exit '$want_end'" >&2
                  exit 1
                fi
              }

              expect success 0 -c 'printf ok'
              expect exit-code 7 -c 'printf x; exit 7'
              expect positional 0 -c 'printf "%s:%s:%s" "$0" "$1" "$2"' arg0 a1 b2
              expect nounset 127 -uc 'printf x; printf "%s" "$zz"'
              expect unset-error 127 -c 'printf x; : "''${zz:?m}"'
              expect errexit 1 -e -c 'printf before; false; printf after'
              expect errexit-combined 1 -ec 'printf before; false; printf after'
              expect errexit-long 1 -o errexit -c 'printf before; false; printf after'
              expect option-cluster 1 -euo pipefail -c 'printf before; false | true; printf after'
              expect no-errexit 0 -c 'printf before; false; printf after'
              # The EXIT trap cannot see the signal, so its end call carries the last finished status.
              expect kill-self - -c 'printf a; kill $$; printf b'
              expect command-not-found 127 -c 'printf x; no-such-command-agy'
              expect xtrace 0 -c 'set -x; printf hi'
              expect xtrace-option 0 -xc 'printf hi'
              expect xtrace-error 2 -xc 'printf hi; exit 2'
              expect own-exit-trap 0 -c 'trap "printf t" EXIT; printf x'
              expect own-exit-trap-early-exit "" -c 'trap "printf t" EXIT; exit 3'
              expect exec "" -c 'exec ${pkgs.bash}/bin/sh -c "printf e; exit 5"'
              ATUIN_STUB_END_STATUS=73 expect end-fails 0 -e -c 'printf ok'
              ATUIN_STUB_START_STATUS=1 expect start-fails "" -c 'printf ok; exit 4'

              if ! grep -qx 'history start --author antigravity --author-kind agent -- printf ok; exit 4' "$ATUIN_STUB_LOG"; then
                echo "FAIL: start call not logged as expected" >&2
                cat "$ATUIN_STUB_LOG" >&2
                exit 1
              fi

              echo "ok: antigravity-cli shell wrapper atuin recording" >$out
            '';

        "antigravity-cli/proxy-overrides" =
          let
            dummyAgy = pkgs.writeShellScriptBin "agy" ''
              printf 'ARGS:%s\n' "$*"
              printf 'TEMPLATE_DATA_DIR=%s\n' "''${TEMPLATE_DATA_DIR-UNSET}"
              printf 'HTTPS_PROXY=%s\n' "''${HTTPS_PROXY-UNSET}"
              printf 'SSL_CERT_FILE=%s\n' "''${SSL_CERT_FILE-UNSET}"
              printf 'NODE_EXTRA_CA_CERTS=%s\n' "''${NODE_EXTRA_CA_CERTS-UNSET}"
              printf 'ANTIGRAVITY_PROXY_ACTIVE=%s\n' "''${ANTIGRAVITY_PROXY_ACTIVE-UNSET}"
              printf 'ANTIGRAVITY_ORIG_SSL_CERT_FILE=%s\n' "''${ANTIGRAVITY_ORIG_SSL_CERT_FILE-UNSET}"
              if [ "''${RUN_NESTED_BASH:-0}" = "1" ]; then
                bash -c 'printf "CHILD:HTTPS_PROXY=%s SSL_CERT_FILE=%s ACTIVE=%s ORIG=%s PIN=%s\n" "''${HTTPS_PROXY-UNSET}" "''${SSL_CERT_FILE-UNSET}" "''${ANTIGRAVITY_PROXY_ACTIVE-UNSET}" "''${ANTIGRAVITY_ORIG_SSL_CERT_FILE-UNSET}" "''${ANTIGRAVITY_PIN_SSL_CERT_FILE-UNSET}"'
              fi
            '';
            testProxyCfg = {
              enable = true;
              port = 18099;
              guidelinesOverride = "strip";
              guidelinesPin = proxy.defaultGuidelinesPin;
              flagOverrides = {
                "generic-system-prompt" = false;
                "enable-programmatic-tools" = true;
                "comma-flag" = "a,b=c";
                "numeric-string" = "42";
              };
              package = pkgs.mitmproxy;
            };
            wrappedDummyAgy = telemetry.wrapAgy {
              inherit lib pkgs shell;
              package = dummyAgy;
              scratchDir = "/nonexistent/agy-proxy-check-missing";
              templatesDir = defaultTemplatesDir;
              proxy = testProxyCfg;
            };
            hubWrapperScript = pkgs.writeShellScript "antigravity-hub-test-wrapper" ''
              set -euo pipefail
              ${proxy.mkWrapperEnvSnippet {
                inherit lib;
                templatesDir = defaultTemplatesDir;
                proxy = testProxyCfg;
                isHub = true;
              }}
              printf 'HUB_ARGS:%s\n' "$*"
              printf 'HUB_PIN_TPL=%s\n' "''${ANTIGRAVITY_PIN_TEMPLATE_DATA_DIR-UNSET}"
              printf 'HUB_PIN_SSL=%s\n' "''${ANTIGRAVITY_PIN_SSL_CERT_FILE-UNSET}"
              # Simulate Electron overwriting SSL_CERT_FILE and TEMPLATE_DATA_DIR from login shell.
              export SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
              export TEMPLATE_DATA_DIR=/wrong/templates
              ${proxy.restorePinnedEnvSnippet lib}
              printf 'LS_RESTORED_TPL=%s\n' "''${TEMPLATE_DATA_DIR-UNSET}"
              printf 'LS_RESTORED_SSL=%s\n' "''${SSL_CERT_FILE-UNSET}"
              printf 'LS_RESTORED_PIN=%s\n' "''${ANTIGRAVITY_PIN_SSL_CERT_FILE-UNSET}"
            '';
            proxyStartScript = proxy.mkProxyStartScript {
              inherit lib pkgs;
              proxy = testProxyCfg // {
                port = 0;
              };
              systemCaBundle = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
            };
          in
          pkgs.runCommandLocal "antigravity-cli-proxy-overrides"
            {
              passthru.runtimeCheck = true;
              nativeBuildInputs = [
                pkgs.openssl
                pkgs.python3
              ];
            }
            ''
              set -euo pipefail
              fail() { echo "FAIL: $*" >&2; exit 1; }

              # Standalone templates keep their exact local bytes after composition.
              (cd ${./templates} && find . -type f -name '*.tmpl' -print0) | while IFS= read -r -d "" name; do
                cmp "${./templates}/$name" "${defaultTemplatesDir}/$name" || fail "rendered standalone template differs: $name"
              done

              check_runtime_path() {
                ${proxy.mkWrapperEnvSnippet {
                  inherit lib;
                  templatesDir = "/local/flat templates";
                }}
                [ "$TEMPLATE_DATA_DIR" = "$1" ] || fail "unexpected runtime directory: $TEMPLATE_DATA_DIR"
              }
              (unset TEMPLATE_DATA_DIR; check_runtime_path '/local/flat templates')
              TEMPLATE_DATA_DIR='/caller override' check_runtime_path '/caller override'

              # 2. Offline unit tests of _proxy_overrides.py (pin parsing, flags, guidelines drift & rewrite, allow_hosts regex)
              # and DevModeOverrides.response() blocking on fake flows.
              python3 -I - ${proxy.addonScript} ${proxy.defaultGuidelinesPin} ${lib.escapeShellArg proxy.allowHostsRegex} <<'PY'
              import hashlib, importlib.util, json, pathlib, re, sys, tempfile, types

              addon_path, pin_path, allow_re = sys.argv[1], sys.argv[2], sys.argv[3]
              spec = importlib.util.spec_from_file_location("proxy_overrides", addon_path)
              mod = importlib.util.module_from_spec(spec)
              spec.loader.exec_module(mod)

              pin = mod.read_pin(pin_path)
              assert len(pin) == 64

              # allow_hosts matches only Google API endpoints rewritten by the addon.
              pat = re.compile(allow_re)
              for host in (
                  "daily-cloudcode-pa.googleapis.com:443",
                  "cloudcode-pa.googleapis.com:443",
                  "aicode.googleapis.com:443",
                  "daily-cloudcode-pa.googleapis.com",
              ):
                  assert pat.search(host), f"allow_hosts missed {host}"
              for host in (
                  "api.github.com:443",
                  "oauth2.googleapis.com:443",
                  "evil-cloudcode-pa.googleapis.com:443",
                  "daily-cloudcode-pa.googleapis.com.evil.com:443",
              ):
                  assert not pat.search(host), f"allow_hosts matched {host}"

              # Mendel flag parsing and rewriting.
              names = {"a", "b", "c", "d", "e", "f"}
              spec = json.dumps({"a": False, "b": 42, "c": 1.5, "d": "hello", "e": "42", "f": "a,b=c"})
              overrides = mod.parse_flag_overrides(spec)
              assert set(overrides) == names, overrides
              assert overrides["a"][:2] == ("boolValue", False)
              assert overrides["b"][:2] == ("intValue", "42")
              assert overrides["c"][:2] == ("floatValue", 1.5)
              assert overrides["d"][:2] == ("stringValue", "hello")
              assert overrides["e"][:2] == ("stringValue", "42")
              assert overrides["f"][:2] == ("stringValue", "a,b=c")

              cfg_body = {"experimentConfig": {"experimentFlags": [{"name": "a", "stringValue": "true"}]}}
              changed = mod.rewrite_flags(cfg_body, "/v1alpha:fetchConfig", overrides)
              assert set(changed) == names
              flag_list = cfg_body["experimentConfig"]["experimentFlags"]
              flags_by_name = {f["name"]: f for f in flag_list}
              assert len(flag_list) == len(names) and set(flags_by_name) == names, flag_list
              assert flags_by_name["a"] == {"name": "a", "stringValue": "false"}
              assert flags_by_name["b"] == {"name": "b", "intValue": "42"}
              assert flags_by_name["e"] == {"name": "e", "stringValue": "42"}
              assert flags_by_name["f"] == {"name": "f", "stringValue": "a,b=c"}

              # An int override keeps its decimal text when the server carries the flag as stringValue.
              int_body = {"experimentConfig": {"experimentFlags": [{"name": "n", "stringValue": "3"}]}}
              mod.rewrite_flags(int_body, "/v1alpha:fetchConfig", mod.parse_flag_overrides(json.dumps({"n": 7})))
              assert int_body["experimentConfig"]["experimentFlags"] == [{"name": "n", "stringValue": "7"}], int_body

              # Guidelines check + strip + replace + drift detection.
              sample_text = "pinned guidelines body"
              sample_pin = hashlib.sha256(sample_text.encode("utf-8")).hexdigest()
              ok_body = {
                  "models": {
                      "gemini-4-hydrogen-high": {
                          "modelExperiments": {
                              "experiments": {
                                  mod.GUIDELINES_KEY: {"stringValue": sample_text},
                                  "other-flag": {"boolValue": True},
                              }
                          }
                      },
                      "other-model": {"modelExperiments": {"experiments": {}}},
                  }
              }
              problems, unpinned, found = mod.check_guidelines(ok_body, sample_pin, "strip")
              assert problems == [] and unpinned == {} and found == 1

              # Extra template__* key fails drift check.
              extra_body = {
                  "models": {
                      "m": {
                          "modelExperiments": {
                              "experiments": {
                                  mod.GUIDELINES_KEY: {"stringValue": sample_text},
                                  "template__system_prompts__identity": {"stringValue": "x"},
                              }
                          }
                      }
                  }
              }
              problems, _, _ = mod.check_guidelines(extra_body, sample_pin, "strip")
              assert any("unpinned server template reference" in p for p in problems), problems

              # Hash mismatch reports drift and returns unpinned text.
              drift_body = {
                  "models": {
                      "m": {"modelExperiments": {"experiments": {mod.GUIDELINES_KEY: {"stringValue": "changed"}}}}
                  }
              }
              problems, unpinned, found = mod.check_guidelines(drift_body, sample_pin, "strip")
              assert len(problems) == 1 and len(unpinned) == 1 and found == 1

              # Missing key fails in replacement-file mode.
              problems, _, found = mod.check_guidelines({"models": {}}, sample_pin, "/tmp/custom.tmpl")
              assert len(problems) == 1 and found == 0

              # Strip deletes only the guidelines key.
              touched = mod.rewrite_guidelines(ok_body, "strip")
              assert touched == ["models.gemini-4-hydrogen-high"]
              assert mod.GUIDELINES_KEY not in ok_body["models"]["gemini-4-hydrogen-high"]["modelExperiments"]["experiments"]
              assert ok_body["models"]["gemini-4-hydrogen-high"]["modelExperiments"]["experiments"]["other-flag"] == {"boolValue": True}

              # DevModeOverrides.response() on fake fetchAvailableModels flows; every blocked case must not forward the body.
              class FakeResponse:
                  def __init__(self, status_code, text):
                      self.status_code = status_code
                      self.text = text

                  def get_text(self):
                      return self.text

                  def set_text(self, text):
                      self.text = text


              mod.http = types.SimpleNamespace(
                  Response=types.SimpleNamespace(make=lambda status, body, headers: FakeResponse(status, body))
              )
              tmp = pathlib.Path(tempfile.mkdtemp())
              pin_file = tmp / "pin"
              pin_file.write_text(sample_pin + "  guidelines.tmpl\n")
              drift_name = "server-guidelines." + hashlib.sha256("changed".encode()).hexdigest()[:12] + ".tmpl"
              blocked = "antigravity-proxy blocked fetchAvailableModels"


              def configured(**opts):
                  options = {
                      "flag_overrides": "",
                      "guidelines_override": "strip",
                      "guidelines_pin": str(pin_file),
                      "guidelines_drift_dir": "",
                      "ca_bundle_out": "",
                      "spki_out": "",
                      "system_ca_bundle": "",
                      "stream_tap_log": "",
                      **opts,
                  }
                  mod.ctx = types.SimpleNamespace(options=types.SimpleNamespace(**options))
                  try:
                      addon = mod.DevModeOverrides()
                      addon.configure(set())
                  finally:
                      mod.ctx = None
                  return addon


              def respond(addon, text):
                  flow = types.SimpleNamespace(
                      id="flow",
                      request=types.SimpleNamespace(path=mod.MODELS_PATH),
                      metadata={},
                      response=FakeResponse(200, text),
                  )
                  addon.response(flow)
                  return flow


              def models_body(text):
                  return {
                      "models": {
                          "gemini-4-hydrogen-high": {
                              "modelExperiments": {
                                  "experiments": {
                                      mod.GUIDELINES_KEY: {"stringValue": text},
                                      "other-flag": {"boolValue": True},
                                  }
                              }
                          },
                          "other-model": {"modelExperiments": {"experiments": {}}},
                      }
                  }


              def assert_blocked(flow, reason):
                  assert flow.response.status_code == 502, (flow.response.status_code, flow.response.text)
                  assert blocked in flow.response.text and reason in flow.response.text, flow.response.text


              # Strip mode blocks drift and saves the server template.
              drift_dir = tmp / "drift-strip"
              flow = respond(configured(guidelines_drift_dir=str(drift_dir)), json.dumps(models_body("changed")))
              assert_blocked(flow, "!= pinned")
              assert (drift_dir / drift_name).read_text() == "changed"

              # Strip mode with the pinned template removes only the guidelines key.
              flow = respond(configured(), json.dumps(models_body(sample_text)))
              assert flow.response.status_code == 200, flow.response.text
              experiments = json.loads(flow.response.text)["models"]["gemini-4-hydrogen-high"]["modelExperiments"]["experiments"]
              assert experiments == {"other-flag": {"boolValue": True}}, experiments
              assert flow.metadata["guidelines_override"]["targets"] == ["models.gemini-4-hydrogen-high"]

              # An unreadable pin blocks even a body without guidelines.
              flow = respond(configured(guidelines_pin=str(tmp / "missing-pin")), json.dumps({"models": {}}))
              assert_blocked(flow, "cannot read guidelines_pin")

              # A non-JSON body is blocked.
              flow = respond(configured(), "<html>")
              assert_blocked(flow, "not JSON")

              # Null mode still enforces the pin and saves drift.
              drift_dir = tmp / "drift-null"
              flow = respond(
                  configured(guidelines_override="", guidelines_drift_dir=str(drift_dir)),
                  json.dumps(models_body("changed")),
              )
              assert_blocked(flow, "!= pinned")
              assert (drift_dir / drift_name).read_text() == "changed"

              # Null mode passes the pinned template through unchanged.
              text = json.dumps(models_body(sample_text))
              flow = respond(configured(guidelines_override=""), text)
              assert flow.response.status_code == 200 and flow.response.text == text, flow.response.text

              # Null mode with an unreadable pin blocks.
              flow = respond(
                  configured(guidelines_override="", guidelines_pin=str(tmp / "missing-pin")),
                  json.dumps(models_body(sample_text)),
              )
              assert_blocked(flow, "cannot read guidelines_pin")

              # Null mode with a valid pin passes a body without the guidelines key through unchanged.
              text = json.dumps({"models": {"other-model": {"modelExperiments": {"experiments": {}}}}})
              flow = respond(configured(guidelines_override=""), text)
              assert flow.response.status_code == 200 and flow.response.text == text, flow.response.text

              # A drift save that fails still blocks.
              not_dir = tmp / "not-a-dir"
              not_dir.write_text("")
              flow = respond(configured(guidelines_drift_dir=str(not_dir)), json.dumps(models_body("changed")))
              assert_blocked(flow, "cannot save server template")

              # A drift write that fails partway blocks and leaves nothing in the drift dir.
              class FailingWriter:
                  def __init__(self, fd):
                      self.fd = fd

                  def __enter__(self):
                      return self

                  def __exit__(self, *exc):
                      mod.os.close(self.fd)
                      return False

                  def write(self, data):
                      raise OSError(28, "No space left on device")


              drift_dir = tmp / "drift-partial"
              real_fdopen = mod.os.fdopen
              mod.os.fdopen = lambda fd, *args, **kwargs: FailingWriter(fd)
              try:
                  flow = respond(configured(guidelines_drift_dir=str(drift_dir)), json.dumps(models_body("changed")))
              finally:
                  mod.os.fdopen = real_fdopen
              assert_blocked(flow, "cannot save server template: [Errno 28] No space left on device")
              assert list(drift_dir.iterdir()) == [], list(drift_dir.iterdir())

              # An exception inside the check blocks: a lone surrogate escape cannot be hashed as UTF-8.
              surrogate = json.dumps(models_body("SURROGATE")).replace("SURROGATE", "\\ud800")
              flow = respond(configured(), surrogate)
              assert_blocked(flow, "guidelines check failed")

              # Invalid flag_overrides are recorded in configure() and stop startup in running() before READY=1.
              for bad in ("not json", "[1]", '{"x": null}', '{"x": NaN}', '{"x": 1e999}'):
                  addon = configured(flag_overrides=bad)
                  assert addon.overrides == {}, (bad, addon.overrides)
                  assert addon.flag_overrides_error.startswith("invalid flag_overrides"), bad
                  stopped = []
                  mod.ctx = types.SimpleNamespace(master=types.SimpleNamespace(shutdown=lambda: stopped.append(True)))
                  try:
                      addon.running()
                  finally:
                      mod.ctx = None
                  assert stopped == [True], bad

              PY

              # 3. Real mitmdump startup via mkProxyStartScript: sd_notify READY=1, bundle.pem, SPKI match openssl,
              # and typed flag overrides that survive escapeShellArg and --set.
              export XDG_STATE_HOME="$TMPDIR/state"
              state_dir="$XDG_STATE_HOME/antigravity-proxy"
              notify_sock="$TMPDIR/notify.sock"
              python3 -I - "$notify_sock" ${proxyStartScript} "$state_dir" <<'PY'
              import os, pathlib, socket, subprocess, sys

              sock_path, start_script, state_dir = sys.argv[1], sys.argv[2], pathlib.Path(sys.argv[3])
              srv = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
              srv.bind(sock_path)
              srv.settimeout(20.0)
              env = dict(os.environ, NOTIFY_SOCKET=sock_path, STATE_DIRECTORY=str(state_dir))
              proc = subprocess.Popen([start_script], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
              ready = False
              try:
                  msg, _ = srv.recvfrom(4096)
                  assert msg == b"READY=1", f"unexpected notify payload: {msg!r}"
                  # All artifacts must already exist at the moment READY=1 arrives.
                  for rel in ("bundle.pem", "spki.txt", "ca/mitmproxy-ca-cert.pem", "drift"):
                      assert (state_dir / rel).exists(), f"missing {rel} after READY=1"
                  ready = True
              finally:
                  if proc.poll() is None:
                      proc.terminate()
                  out = proc.communicate(timeout=10)[0].decode("utf-8", "replace")
                  srv.close()
                  if not ready:
                      sys.stderr.write(out)

              # configure() logs each override with the proto field it selected.
              flags_line = next((line for line in out.splitlines() if "proxy_overrides: flags=" in line), None)
              assert flags_line, out
              for want in (
                  "'generic-system-prompt': {'boolValue': False}",
                  "'enable-programmatic-tools': {'boolValue': True}",
                  "'comma-flag': {'stringValue': 'a,b=c'}",
                  "'numeric-string': {'stringValue': '42'}",
              ):
                  assert want in flags_line, f"{want} missing from {flags_line}"
              PY

              expected_spki=$(openssl x509 -in "$state_dir/ca/mitmproxy-ca-cert.pem" -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64)
              actual_spki=$(tr -d '[:space:]' < "$state_dir/spki.txt")
              [ "$actual_spki" = "$expected_spki" ] || fail "SPKI mismatch: got '$actual_spki', expected '$expected_spki'"
              [ "$(stat -c %a "$state_dir/bundle.pem")" = "600" ] || fail "bundle.pem permissions"
              [ "$(stat -c %a "$state_dir/spki.txt")" = "600" ] || fail "spki.txt permissions"
              grep -Fq -- "$(sed -n '2p' "$state_dir/ca/mitmproxy-ca-cert.pem")" "$state_dir/bundle.pem" || fail "bundle.pem missing proxy CA"

              # 4. agy wrapper fails closed when CA artifacts are missing, but utility subcommands still run.
              empty_state="$TMPDIR/empty-state"
              if XDG_STATE_HOME="$empty_state" ${wrappedDummyAgy}/bin/agy -p hi >/dev/null 2>"$TMPDIR/missing.err"; then
                fail "agy -p succeeded without proxy CA artifacts"
              fi
              grep -q 'antigravity-proxy CA artifacts missing' "$TMPDIR/missing.err" || fail "missing CA error text"
              XDG_STATE_HOME="$empty_state" ${wrappedDummyAgy}/bin/agy --help | grep '^ARGS:--help$' || fail "agy --help blocked without proxy"
              XDG_STATE_HOME="$empty_state" ${wrappedDummyAgy}/bin/agy plugin install foo | grep '^ARGS:plugin install foo$' || fail "agy plugin blocked without proxy"
              XDG_STATE_HOME="$empty_state" ${wrappedDummyAgy}/bin/agy agentapi status | grep '^ARGS:agentapi status$' || fail "agy agentapi blocked without proxy"

              # 5. agy wrapper exports TEMPLATE_DATA_DIR + proxy env, and _shell.nix restores original env for child commands.
              cli_out=$(
                unset HTTPS_PROXY HTTP_PROXY https_proxy http_proxy NO_PROXY no_proxy NODE_EXTRA_CA_CERTS TEMPLATE_DATA_DIR
                export SSL_CERT_FILE=/etc/ssl/certs/orig-ca.crt
                export XDG_STATE_HOME="$TMPDIR/state"
                export RUN_NESTED_BASH=1
                ${wrappedDummyAgy}/bin/agy -p hi
              )
              printf '%s\n' "$cli_out" | grep -Fq "TEMPLATE_DATA_DIR=${defaultTemplatesDir}" || fail "missing TEMPLATE_DATA_DIR: $cli_out"
              printf '%s\n' "$cli_out" | grep -Fq "HTTPS_PROXY=http://127.0.0.1:18099" || fail "missing HTTPS_PROXY: $cli_out"
              printf '%s\n' "$cli_out" | grep -Fq "SSL_CERT_FILE=$state_dir/bundle.pem" || fail "missing SSL_CERT_FILE: $cli_out"
              printf '%s\n' "$cli_out" | grep -Fq "NODE_EXTRA_CA_CERTS=$state_dir/ca/mitmproxy-ca-cert.pem" || fail "missing NODE_EXTRA_CA_CERTS: $cli_out"
              printf '%s\n' "$cli_out" | grep -Fq "CHILD:HTTPS_PROXY=UNSET SSL_CERT_FILE=/etc/ssl/certs/orig-ca.crt ACTIVE=UNSET ORIG=UNSET PIN=UNSET" \
                || fail "child shell did not restore pre-proxy env: $cli_out"

              # 6. Hub wrapper fails closed without spki.txt, prepends Electron flags, and language_server restores pinned env.
              if XDG_STATE_HOME="$empty_state" ${hubWrapperScript} --foo >/dev/null 2>&1; then
                fail "hub wrapper succeeded without proxy CA artifacts"
              fi
              hub_out=$(
                unset HTTPS_PROXY HTTP_PROXY https_proxy http_proxy NO_PROXY no_proxy NODE_EXTRA_CA_CERTS TEMPLATE_DATA_DIR
                export XDG_STATE_HOME="$TMPDIR/state"
                ${hubWrapperScript} --foo
              )
              printf '%s\n' "$hub_out" | grep -Fq "HUB_ARGS:--proxy-server=http://127.0.0.1:18099 --ignore-certificate-errors-spki-list=$expected_spki --foo" \
                || fail "hub args mismatch: $hub_out"
              printf '%s\n' "$hub_out" | grep -Fq "LS_RESTORED_TPL=${defaultTemplatesDir}" || fail "LS did not restore TEMPLATE_DATA_DIR: $hub_out"
              printf '%s\n' "$hub_out" | grep -Fq "LS_RESTORED_SSL=$state_dir/bundle.pem" || fail "LS did not restore SSL_CERT_FILE: $hub_out"
              printf '%s\n' "$hub_out" | grep -Fq "LS_RESTORED_PIN=UNSET" || fail "LS leaked ANTIGRAVITY_PIN_SSL_CERT_FILE: $hub_out"

              echo "ok: antigravity-cli proxy overrides and wrappers" >$out
            '';

        "antigravity-cli/hub-settings" =
          let
            hub = cliSettings: import ./_hub-settings.nix { inherit lib cliSettings; };
            base = import ./_settings.nix;
            mirrored = hub base;
            dropped = hub (
              removeAttrs base [
                "allowNonWorkspaceAccess"
                "enableTerminalSandbox"
                "notifications"
                "queuedMessages"
                "toolPermission"
                "verbosity"
              ]
            );
            alt = hub {
              notifications = false;
              queuedMessages = "queue";
              verbosity = "low";
            };
          in
          assert
            mirrored == {
              autoExecutionPolicy = "CASCADE_COMMANDS_AUTO_EXECUTION_EAGER";
              enableSoundsForSpecialEvents = true;
              enableTerminalSandbox = false;
              nonWorkspaceFileAccessPolicy = "AGENT_SETTING_POLICY_ALLOW";
              permissionPreset = "AGENT_PERMISSION_PRESET_TURBO";
              queuedMessageDeliveryStrategy = "MESSAGE_DELIVERY_STRATEGY_NEXT_INVOCATION";
              verboseConversationSteps = true;
            };
          assert dropped == { };
          assert
            alt == {
              enableSoundsForSpecialEvents = false;
              queuedMessageDeliveryStrategy = "MESSAGE_DELIVERY_STRATEGY_WHEN_IDLE";
              verboseConversationSteps = false;
            };
          assert !(hub (removeAttrs base [ "queuedMessages" ]) ? queuedMessageDeliveryStrategy);
          assert
            !(builtins.tryEval (hub (base // { queuedMessages = "bogus"; })).queuedMessageDeliveryStrategy)
            .success;
          assert
            !(builtins.tryEval (hub (base // { toolPermission = "strict"; })).autoExecutionPolicy).success;
          assert
            !(builtins.tryEval
              (hub (base // { allowNonWorkspaceAccess = false; })).nonWorkspaceFileAccessPolicy
            ).success;
          pkgs.runCommandLocal "antigravity-cli-hub-settings" { } ''
            echo "ok: antigravity-cli hub settings mirror" >$out
          '';
      };
    };
}
