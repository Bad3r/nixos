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

        ''
        + builtins.readFile ../../../tests/antigravity-cli/rm-shim-mount-guard.sh;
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
            (
              ''
                apply_config=${lib.getExe applyConfig}
                mcp_template=${mcpTemplate}
                hooks_template=${hooksTemplate}
                plugins_template=${pluginsTemplate}
                user_settings_template=${userSettingsTemplate}
                state_template=${stateTemplate}
                cli_settings_template=${cliSettingsTemplate}
                hub_storage_template=${hubStorageTemplate}
                reduced_mcp_template=${reducedMcpTemplate}
                reduced_hooks_template=${reducedHooksTemplate}
                reduced_plugins_template=${reducedPluginsTemplate}
                reduced_user_settings_template=${reducedUserSettingsTemplate}
                reduced_state_template=${reducedStateTemplate}
                reduced_cli_template=${reducedCliTemplate}
                reduced_hub_template=${reducedHubTemplate}
                live_mcp=${liveMcp}
                live_hooks=${liveHooks}
                live_config=${liveConfig}
                live_cli_settings=${liveCliSettings}
                live_hub_storage=${liveHubStorage}

              ''
              + builtins.readFile ../../../tests/antigravity-cli/activation-merge.sh
            );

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
            (
              ''
                unpatched=${unpatched}
                patched=${patched}
                patched_overrides=${patchedOverrides}
                patch_sets=${lib.escapeShellArg (lib.concatStringsSep "," binaryPatches.patchSets)}
                gravityfalls=${lib.getExe gravityFalls}
                templates_source=${./templates}
                default_templates=${defaultTemplatesDir}
                wrapped_default=${wrappedDefault}
                shipped_templates=${gravityFallsFlake.packages.${system}.templates}
                wrapped_custom=${wrappedCustom}
                custom_templates=${wrappedCustom.templatesDir}
                binary_patches_test=${../../../tests/antigravity-cli/binary_patches.py}
                binary_patch_overrides_test=${../../../tests/antigravity-cli/binary_patch_overrides.py}

              ''
              + builtins.readFile ../../../tests/antigravity-cli/binary-patches.sh
            );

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
          in
          pkgs.runCommandLocal "antigravity-cli-prompt-templates"
            {
              passthru.runtimeCheck = true;
              nativeBuildInputs = [
                pkgs.jq
                pkgs.python3
              ];
            }
            (
              ''
                unpatched_agy=${wrap unpatched}/bin/agy
                patched_agy=${wrapped}/bin/agy
                fake_gemini=${../../../tests/antigravity-cli/fake_gemini.py}

              ''
              + builtins.readFile ../../../tests/antigravity-cli/prompt-templates.sh
            );

        "antigravity-cli/agentapi-shims" =
          pkgs.runCommandLocal "antigravity-cli-agentapi-shims" { passthru.runtimeCheck = true; }
            (
              ''
                agentapi_shims=${lib.getExe agentapiShimsScript}

              ''
              + builtins.readFile ../../../tests/antigravity-cli/agentapi-shims.sh
            );

        "antigravity-cli/shell-wrapper" =
          pkgs.runCommandLocal "antigravity-cli-shell-wrapper" { passthru.runtimeCheck = true; }
            (
              ''
                wrapper_dir=${shell.antigravityBashWrapper}/bin
                rm_shim_dir=${shell.rmShim}/bin
                coreutils_dir=${pkgs.coreutils}/bin
                unshare=${pkgs.util-linux}/bin/unshare
                mount_guard=${lib.getExe mountGuardFixture}
                adc_relative_path=${lib.escapeShellArg (import ./_google-developer-knowledge.nix).relativePath}
                # Keep config.flake.lib.agents.scratchDir forced during eval.
                [ -n "${scratchDir}" ]

              ''
              + builtins.readFile ../../../tests/antigravity-cli/shell-wrapper.sh
            );

        "antigravity-cli/shell-wrapper-atuin" =
          pkgs.runCommandLocal "antigravity-cli-shell-wrapper-atuin" { passthru.runtimeCheck = true; }
            (
              ''
                plain_dir=${shell.antigravityBashWrapper}/bin
                recording_dir=${shellAtuin.antigravityBashWrapper}/bin
                base_path=${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin:${pkgs.diffutils}/bin
                sh=${pkgs.bash}/bin/sh

              ''
              + builtins.readFile ../../../tests/antigravity-cli/shell-wrapper-atuin.sh
            );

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
            (
              ''
                templates_source=${./templates}
                default_templates=${defaultTemplatesDir}
                wrapper_env=${
                  pkgs.writeText "antigravity-wrapper-env.sh" (
                    proxy.mkWrapperEnvSnippet {
                      inherit lib;
                      templatesDir = "/local/flat templates";
                    }
                  )
                }
                proxy_addon=${proxy.addonScript}
                guidelines_pin=${proxy.defaultGuidelinesPin}
                allow_hosts=${lib.escapeShellArg proxy.allowHostsRegex}
                proxy_start=${proxyStartScript}
                wrapped_agy=${wrappedDummyAgy}/bin/agy
                hub_wrapper=${hubWrapperScript}
                proxy_overrides_test=${../../../tests/antigravity-cli/proxy_overrides_test.py}
                proxy_startup_test=${../../../tests/antigravity-cli/proxy_startup.py}

              ''
              + builtins.readFile ../../../tests/antigravity-cli/proxy-overrides.sh
            );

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
