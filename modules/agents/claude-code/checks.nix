{
  config,
  inputs,
  lib,
  ...
}:
{
  perSystem =
    { pkgs, system, ... }:
    let
      renderWrapper =
        { installMethods }:
        import ./_launcher.nix {
          inherit
            lib
            pkgs
            installMethods
            ;
          inherit (config.flake.lib.agents) scratchDir;
          claudePkg = "/nix/store/test-claude";
          bunInstallDir = "/nix/store/test-bun";
          externalBinary = "/nix/store/test-external/bin/claude";
          launcherDir = "/home/test/.local/bin";
        };
      installMethodVariants = {
        bun = {
          bun.enable = true;
          nix.enable = false;
        };
        nix = {
          bun.enable = false;
          nix.enable = true;
        };
        external = {
          bun.enable = false;
          nix.enable = false;
        };
      };
      variants = lib.mapAttrs (
        _name: installMethods: renderWrapper { inherit installMethods; }
      ) installMethodVariants;
      wrapperPaths = lib.mapAttrs (_: wrapper: lib.getExe wrapper.claudeWrapped) variants;
      # Hand translations of the two consumer regexes, the only pieces of the
      # contract evaluated outside the build script below.
      targetLinePattern = ''^[[:space:]]*target=('/[^']+'|"/[^"]+"|/[^[:space:]#]+)[[:space:]]*$'';
      shebangLinePattern = ".*[/[:space:]](bash|dash|zsh|ksh|ash|sh)([[:space:]].*)?";
      # writeShellScriptBin prepends "#!${pkgs.runtimeShell}", so the shebang
      # the classifier sees is never part of wrapperBody.
      wrapperShebangLine = "#!${pkgs.runtimeShell}";
      # Every regex the build script recovers from shell-wrapper.patch. The
      # check below opts into CI's runtime build (passthru.runtimeCheck), so
      # the script does run there, but only on `nix build`; pinning each
      # literal here additionally fails eval, catching a patch-side drift in
      # `nix flake check --no-build` without waiting on a full build.
      patchRegexLiterals = {
        shebang = ''/(?:^|[/\s])(?:bash|dash|zsh|ksh|ash|sh)(?:\s|$)/'';
        target = ''/^\s*target=(?:"([^"]+)"|'([^']+)'|([^\s#]+))\s*$/m'';
        exec = ''/^\s*exec\s+(?:-a\s+(?:"[^"]*"|'[^']*'|\S+)\s+)?(["'])(\/[^"'\n]*\/\.[^"'\n/]+-wrapped_*)\1/m'';
      };
      shellWrapperPatchText = builtins.readFile ../../../packages/tweakcc/shell-wrapper.patch;
      driftedPatchRegexes = lib.attrNames (
        lib.filterAttrs (_name: literal: !(lib.hasInfix literal shellWrapperPatchText)) patchRegexLiterals
      );
      wrapperTargetCounts = lib.mapAttrs (
        _name: wrapper:
        lib.count (line: builtins.match targetLinePattern line != null) (
          lib.splitString "\n" wrapper.wrapperBody
        )
      ) variants;
    in
    {
      checks = {
        "claude-code/wrapper-target-contract" =
          assert lib.assertMsg (driftedPatchRegexes == [ ])
            "packages/tweakcc/shell-wrapper.patch changed its ${lib.concatStringsSep ", " driftedPatchRegexes} regex; re-run the claude-code/wrapper-target-contract build and update modules/agents/claude-code/checks.nix";
          assert lib.assertMsg (builtins.match shebangLinePattern wrapperShebangLine != null)
            "claude-code wrapper shebang ${wrapperShebangLine} is not classified as a shell launcher by packages/tweakcc/shell-wrapper.patch, so the target= resolver is never reached";
          assert lib.assertMsg (lib.all (count: count == 1) (lib.attrValues wrapperTargetCounts))
            "claude-code wrapper lost its single standalone absolute target assignment consumed by packages/tweakcc/shell-wrapper.patch";
          pkgs.runCommandLocal "claude-code-wrapper-target-contract"
            {
              passthru.runtimeCheck = true;
              nativeBuildInputs = [
                pkgs.jq
                pkgs.makeWrapper
                pkgs.nodejs
              ];
            }
            (
              ''
                hello=${lib.getExe pkgs.hello}
                shell_wrapper_patch=${../../../packages/tweakcc/shell-wrapper.patch}
                wrapper_paths=${lib.escapeShellArg (builtins.toJSON wrapperPaths)}
                wrapper_test=${../../../tests/claude-code/wrapper-target.mjs}

              ''
              + builtins.readFile ../../../tests/claude-code/wrapper-target.sh
            );

        "claude-code/launcher-env" =
          let
            nixWrapFlags = import ./_wrap-flags.nix { inherit lib; };
            probeText = ''
              printf 'TEAMMATE=%s\nNONESS=%s\nTELEM=%s\nOBSERVER=%s\nCODEMODE=%s\nARGS=%s\n' \
                "''${CLAUDE_CODE_TEAMMATE_COMMAND-<unset>}" \
                "''${CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC-<unset>}" \
                "''${DISABLE_TELEMETRY-<unset>}" \
                "''${CLAUDE_CODE_EXPERIMENTAL_OBSERVER_AGENTS-<unset>}" \
                "''${CLAUDE_CODE_EXPERIMENTAL_CODE_MODE-<unset>}" \
                "$*"
            '';
            probeTarget = pkgs.writeShellScript "claude-env-probe" probeText;
            probePackage = pkgs.writeShellScriptBin "claude" probeText;
            # Stands in for the Nix-wrapped package with nixos.nix's real wrapProgram flags.
            probePackageWrapped =
              pkgs.runCommandLocal "claude-env-probe-wrapped" { nativeBuildInputs = [ pkgs.makeWrapper ]; }
                ''
                  mkdir -p "$out/bin"
                  cp ${lib.getExe probePackage} "$out/bin/claude"
                  chmod 0755 "$out/bin/claude"
                  wrapProgram "$out/bin/claude" ${nixWrapFlags.setFlags}
                '';
            nixWrappedLauncher = import ./_launcher.nix {
              inherit lib pkgs;
              installMethods = installMethodVariants.nix;
              claudePkg = "${probePackageWrapped}";
              bunInstallDir = "/nix/store/test-bun";
              externalBinary = "/nix/store/test-external/bin/claude";
              scratchDir = "./scratch";
              launcherDir = "/home/test/.local/bin";
            };
            launcher = import ./_launcher.nix {
              inherit lib pkgs;
              installMethods = installMethodVariants.external;
              claudePkg = "/nix/store/test-claude";
              bunInstallDir = "/nix/store/test-bun";
              externalBinary = "${probeTarget}";
              scratchDir = "./scratch";
              launcherDir = "/home/test/.local/bin";
            };
          in
          pkgs.runCommandLocal "claude-code-launcher-env-check" { passthru.runtimeCheck = true; } (
            ''
              claudeBin=${lib.getExe launcher.claudeWrapped}
              nixWrappedClaudeBin=${lib.getExe nixWrappedLauncher.claudeWrapped}
              bareNixWrappedBin=${lib.getExe' probePackageWrapped "claude"}
              session_shell=${launcher.sessionEnv.CLAUDE_CODE_SHELL}
              session_tmpdir=${lib.escapeShellArg launcher.sessionEnv.TMPDIR}
              coreutils_bin=${pkgs.coreutils}/bin

            ''
            + builtins.readFile ../../../tests/claude-code/launcher-env.sh
          );

        "claude-code/notify" =
          let
            inherit (config.flake.lib.agents._internal.hooks.raw.claude-notify.package pkgs) filter;
          in
          pkgs.runCommandLocal "claude-code-notify-check"
            {
              passthru.runtimeCheck = true;
              nativeBuildInputs = [ pkgs.jq ];
            }
            ''
              check() {
                got=$(jq -r -f ${filter} <<<"$1")
                if [ "$got" != "$2" ]; then
                  printf 'FAIL: expected %s, got %s\n' "$2" "$got" >&2
                  exit 1
                fi
              }
              check '{"notification_type":"idle_prompt","cwd":"/w/r"}' \
                "summary='Claude Code · r' body='idle_prompt'"
              # notify-send decodes backslash escapes in the body.
              check '{"message":"C:\\new \\074b\\076 <i>"}' \
                "summary='Claude Code' body='C:\\\\new \\\\074b\\\\076 &lt;i&gt;'"
              touch "$out"
            '';

        # Runs the real claude-code-merge-flags against a fake HOME.
        "claude-code/flag-merge" =
          let
            inherit (import ./_flag-cache.nix { inherit lib pkgs; }) mergeFlags refreshFlags;
            serve =
              name: flags:
              pkgs.writeText name (
                builtins.toJSON { features = lib.mapAttrs (_: value: { inherit value; }) flags; }
              );
            first = serve "first.json" {
              account = false;
              config.limit = 1;
              flaky = true;
              fresh = true;
            };
            second = serve "second.json" {
              account = false;
              config.limit = 2;
              fresh = false;
              nullable = null;
            };
            live = pkgs.writeText "live.json" (
              builtins.toJSON {
                cachedGrowthBookFeatures = {
                  account = true;
                  config.limit = 1;
                  flaky = false;
                  localOnly = "x";
                };
                numStartups = 7;
              }
            );
          in
          pkgs.runCommandLocal "claude-code-flag-merge"
            {
              passthru.runtimeCheck = true;
              nativeBuildInputs = [ pkgs.jq ];
            }
            (
              ''
                merge_flags=${lib.getExe mergeFlags}
                refresh_flags=${lib.getExe refreshFlags}
                live=${live}
                first=${first}
                second=${second}

              ''
              + builtins.readFile ../../../tests/claude-code/flag-merge.sh
            );

        # Runs the CI filter (.github/actions/claude-code) without a network: what it answers
        # itself arrives, and what it passes on fails.
        "claude-code/request-filter" = pkgs.runCommandLocal "claude-code-request-filter-check" {
          passthru.runtimeCheck = true;
          nativeBuildInputs = [
            pkgs.curl
            (import ./_ci.nix {
              inherit lib pkgs;
              claude-code = pkgs.writeShellScriptBin "claude" "env";
            })
          ];
        } (builtins.readFile ../../../tests/claude-code/request-filter.sh);

        # A lock update whose Claude Code no longer takes a patch fails here.
        "claude-code/patched-package" =
          let
            package = import ./_patched.nix {
              inherit pkgs;
              inherit (inputs.llm-agents.packages.${system}) claude-code;
            };
          in
          pkgs.runCommandLocal "claude-code-patched-package-check" { passthru.runtimeCheck = true; } ''
            unpatched=${package}/nix-support/unpatched
            if [ -e "$unpatched" ]; then
              echo "FAIL: claude-code ${package.version} no longer takes these patches:" >&2
              cat "$unpatched" >&2
              exit 1
            fi
            touch "$out"
          '';

        "claude-code/repl-wall-clock" =
          let
            inherit
              (import ./_activation.nix {
                inherit lib pkgs;
                osConfig = { };
                config.xdg.dataHome = "/var/empty";
                claudeSettingsFile = null;
                claudeJsonConfigFile = null;
                stateFile = null;
              })
              replWallClockPatch
              ;
            # A program that carries the initializers as 2.1.358 compiles them.
            source = pkgs.writeText "claude.c" (builtins.readFile ../../../tests/claude-code/repl-wall-clock.c);
          in
          pkgs.runCommandCC "claude-code-repl-wall-clock-check" { passthru.runtimeCheck = true; } (
            ''
              repl_wall_clock_patch=${lib.getExe replWallClockPatch}
              source_file=${source}
              runtime_shell=${pkgs.runtimeShell}

            ''
            + builtins.readFile ../../../tests/claude-code/repl-wall-clock.sh
          );

        "claude-code/telemetry-gates" =
          let
            inherit
              (import ./_activation.nix {
                inherit lib pkgs;
                osConfig = { };
                config.xdg.dataHome = "/var/empty";
                claudeSettingsFile = null;
                claudeJsonConfigFile = null;
                stateFile = null;
              })
              telemetryGatesPatch
              ;
          in
          pkgs.runCommandLocal "claude-code-telemetry-gates-check" { passthru.runtimeCheck = true; } (
            ''
              telemetry_gates_patch=${lib.getExe telemetryGatesPatch}
              runtime_shell=${pkgs.runtimeShell}

            ''
            + builtins.readFile ../../../tests/claude-code/telemetry-gates.sh
          );

        # Runs the real claude-code-apply-config against a fake HOME. This opts
        # into .github/workflows/check.yml's "Run runtime check suites" step via
        # passthru.runtimeCheck; without it CI only forces the drvPath.
        "claude-code/activation-merge" =
          let
            inherit
              (import ./_activation.nix {
                inherit lib pkgs;
                osConfig = { };
                config.xdg.dataHome = "/var/empty";
                claudeSettingsFile = null;
                claudeJsonConfigFile = null;
                stateFile = null;
              })
              applyConfig
              ;
            json = name: value: pkgs.writeText name (builtins.toJSON value);
            settingsTemplate = json "settings-template.json" {
              enabledPlugins."kept@mkt" = true;
              model = "nix-model";
              permissions.allow = [ "Read(**)" ];
            };
            claudeJsonTemplate = json "claude-json-template.json" {
              mcpServers.ctx7 = {
                type = "http";
                url = "https://example.invalid/mcp";
              };
              theme = "dark";
            };
            stateTemplate = json "state-template.json" {
              version = 1;
              settings = [
                "enabledPlugins"
                "model"
                "permissions"
              ];
              claudeJson = [ "theme" ];
              mcpServers = [ "ctx7" ];
            };
            liveSettings = json "live-settings.json" {
              enabledPlugins = {
                "gone@mkt" = true;
                "kept@mkt" = false;
              };
              model = "user-model";
              permissions = {
                additionalDirectories = [ "/tmp" ];
                allow = [ "Bash(ls *)" ];
              };
              # Recorded by the previous switch, no longer declared.
              staleKey = true;
              # Written by Claude, never recorded.
              tui = "fullscreen";
            };
            liveClaudeJson = json "live-claude-json.json" {
              mcpServers = {
                ctx7 = {
                  command = "old";
                  args = [ "old" ];
                };
                mine.command = "keep-me";
                oldNix.command = "gone";
              };
              numStartups = 7;
              staleUi = "x";
              theme = "light";
            };
            previousState = json "previous-state.json" {
              version = 1;
              settings = [
                "enabledPlugins"
                "model"
                "permissions"
                "staleKey"
              ];
              claudeJson = [
                "staleUi"
                "theme"
              ];
              mcpServers = [
                "ctx7"
                "oldNix"
              ];
            };
          in
          pkgs.runCommandLocal "claude-code-activation-merge"
            {
              passthru.runtimeCheck = true;
              nativeBuildInputs = [ pkgs.jq ];
            }
            (
              ''
                apply_config=${lib.getExe applyConfig}
                settings_template=${settingsTemplate}
                claude_json_template=${claudeJsonTemplate}
                state_template=${stateTemplate}
                live_settings=${liveSettings}
                live_claude_json=${liveClaudeJson}
                previous_state=${previousState}

              ''
              + builtins.readFile ../../../tests/claude-code/activation-merge.sh
            );

        "claude-code/websearch-check" =
          let
            plugin = builtins.path {
              path = ./marketplace/kagi-websearch;
              name = "claude-code-kagi-websearch";
            };
            websearchCheck = import ./_websearch-check.nix { inherit lib pkgs plugin; };
            registerSource = builtins.readFile "${plugin}/hooks/register.ts";
            literal =
              name: builtins.head (builtins.match ''.*const ${name} =[[:space:]]*"([^"]*)";.*'' registerSource);
            literals = map literal [
              "SYSTEM"
              "ASK"
              "ERROR_PREFIX"
            ];
          in
          pkgs.runCommandLocal "claude-code-websearch-check-test"
            {
              passthru.runtimeCheck = true;
              nativeBuildInputs = [ pkgs.makeWrapper ];
            }
            (
              ''
                websearch_check=${lib.getExe websearchCheck}
                literals=(${lib.escapeShellArgs literals})
                runtime_shell=${pkgs.runtimeShell}

              ''
              + builtins.readFile ../../../tests/claude-code/websearch-check.sh
            );
      };
    };
}
