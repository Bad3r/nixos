{
  config,
  lib,
  inputs,
  ...
}:
let
  agents = config.flake.lib.agents;
in
{
  perSystem =
    { pkgs, system, ... }:
    let
      # The variant the llm-agents fork builds and pushes to bad3r-nixos.
      codexPkg = inputs.llm-agents.packages.${system}.codex-voice;
      # Exercise the shared plugin options without building the requested programs.
      pluginPrograms = [
        "codex"
        "chatgpt"
      ]
      ++ lib.concatMap (p: lib.optional (p ? program) p.program) (
        builtins.attrValues (import ../_plugins.nix)
      );
      mkPrograms = desktopEnabled: {
        codex.extended.model = "codex-config-check-model";
        codex.extended.plugins =
          (lib.evalModules {
            modules = [
              (import ../_plugin-options.nix "codex")
              {
                options.programs = lib.genAttrs pluginPrograms (name: {
                  extended.enable = lib.mkEnableOption name;
                });
                config.programs.codex.extended.enable = true;
                config.programs.chatgpt.extended.enable = desktopEnabled;
              }
            ];
          }).config.programs.codex.extended.plugins;
        sbx.extended = {
          enable = true;
          finalPackage = pkgs.emptyDirectory;
          limits.maxTtl = 1;
        };
        chatgpt.extended = {
          enable = desktopEnabled;
        }
        // lib.optionalAttrs desktopEnabled {
          finalPackage = {
            unwrapped = pkgs.emptyDirectory;
            version = "1";
          };
        };
      };
      codexNotify = import ./_notify.nix {
        inherit pkgs;
        icon = pkgs.emptyFile;
      };
      mkSettings =
        desktopEnabled: telemetry:
        import ./_settings.nix {
          inherit telemetry;
          osConfig = {
            nix.settings.netrc-file = "/run/user/1000/nix-netrc";
            programs = mkPrograms desktopEnabled;
          };
          configDir = "/home/codex-config-check/.config/codex";
          cacheHome = "/home/codex-config-check/.cache";
          profileDirectory = "/etc/profiles/per-user/codex-config-check";
          inherit
            agents
            lib
            pkgs
            ;
          homeDir = "/home/codex-config-check";
          scratchDir = "/tmp/codex-config-check-scratch";
          inherit codexNotify;
        };
      execPolicy = import ./_exec-policy.nix {
        inherit lib pkgs;
        scratchDir = "/tmp/codex-config-check-scratch";
        profileDirectory = "/etc/profiles/per-user/codex-config-check";
        # /build is the build folder in the Nix sandbox.
        ruledPaths = [ "/build/data/projects" ];
      };
      mkRuntime =
        settings:
        import ./_wrapper.nix {
          inherit lib pkgs codexPkg;
          scratchDir = "/tmp/codex-config-check-scratch";
          inherit (settings) baseSettings nixProjectSettings;
          inherit (execPolicy) codexBashWrapper;
          homeDir = "/home/codex-config-check";
          configDir = "/home/codex-config-check/.config/codex";
        };
      telemetry = import ./_telemetry.nix { inherit pkgs; };
      # Settings for both states of the local telemetry toggle.
      telemetryStates =
        map
          (enabled: {
            name = if enabled then "local telemetry on" else "local telemetry off";
            settings = (mkSettings true (import ./_telemetry.nix { inherit pkgs enabled; })).baseSettings;
          })
          [
            true
            false
          ];
      mkConfigCheck =
        name: settings:
        let
          runtime = mkRuntime settings;
          configTest = pkgs.replaceVars ./_config-check.py {
            executable = lib.getExe codexPkg;
            wrapper = lib.getExe runtime.codexWrapped;
            cliBase = (mkRuntime (mkSettings false telemetry)).baseConfigFile;
          };
        in
        pkgs.runCommandLocal name
          {
            nativeBuildInputs = [
              pkgs.uv
              pkgs.bubblewrap
            ];
            UV_PYTHON = lib.getExe pkgs.python314;
            UV_NO_MANAGED_PYTHON = "1";
            UV_OFFLINE = "1";
            UV_NO_CACHE = "1";
            passthru.runtimeCheck = true;
          }
          ''
            mkdir -p "$PWD/generated"
            ln -s ${runtime.baseConfigFile} "$PWD/generated/config.base.toml"
            ln -s ${runtime.nixProjectsFile} "$PWD/generated/projects.nix.toml"
            uv run --no-project ${configTest}
            touch "$out"
          '';
      configCheck = mkConfigCheck "codex-config-check" (mkSettings true telemetry);
      desktopRuntime = mkRuntime (mkSettings true telemetry);
      browserCacheTest = pkgs.replaceVars ./_browser-cache-check.py {
        checker = desktopRuntime.browserCacheChecker "config.base.toml" "wrapper";
        generated = desktopRuntime.baseConfigFile;
      };
      telemetryCheck = pkgs.replaceVars ./_telemetry-check.py {
        collector = lib.getExe pkgs.opentelemetry-collector-contrib;
        config = telemetry.collectorConfigFile;
      };
    in
    {
      checks = {
        # Fails a Codex bump that would send web.run elsewhere or change what the
        # kagi-search-webrun emulator answers (packages/kagi-search/kagi_search/webrun.py).
        "codex/web-run-contract" =
          let
            src = "${codexPkg.src}/codex-rs";
            pinned = {
              "ext/web-search/web_run_description.md" =
                "dbdaaf0dfa1fbb164f7f4516be147576baa3b0fa23d37f0921158a09393b0f8a";
              # The description every model outside ext/web-search/src/description.rs's list gets.
              "ext/web-search/web_run_compact_description.md" =
                "d16a5a257ea1f2e1e939ef4b48a315d44e25279a0f4249a7e7d63c31787546f5";
              "codex-api/src/search.rs" = "07ded7e075e774555d712072529df327f086ef613487525d42c64038b47943b4";
            };
            # Hosted web_search stays off while web.run is registered. A thread that
            # selects Search MCP gets neither while apps are enabled and
            # requirements.toml does not require standalone_web_search. Otherwise it is
            # treated like an ordinary thread and gets web.run.
            required = [
              {
                file = "features/src/lib.rs";
                needle = ''key: "standalone_web_search"'';
              }
            ];
            # Whole expressions in core/src/tools/spec_plan.rs, whitespace squeezed.
            expressions = [
              {
                expr = ''let standalone_web_search_available = standalone_web_search_enabled(turn_context, model_info) && registered_extension_tool_names.contains(&ToolName::namespaced("web", "run"));'';
                what = "when web.run counts as registered, which keeps hosted web_search off";
              }
              {
                expr = "let web_search_mode = (!suppress_native && !standalone_web_search_available && turn_context.provider.capabilities().web_search) .then_some(turn_context.config.web_search_mode.value());";
                what = "when Codex offers OpenAI's hosted web_search";
              }
              {
                expr = "let standalone_web_search_enabled = !suppress_native && standalone_web_search_enabled(turn_context, model_info);";
                what = "when Codex registers web.run";
              }
              {
                expr = "let suppress_native = suppress_native_search(turn_context, apps_enabled);";
                what = "the apps_enabled that build_tool_router passes to suppress_native_search";
              }
              {
                expr = "let suppress_native = suppress_native_search(turn_context, turn_context.apps_enabled());";
                what = "the apps_enabled that the second tool-plan path passes to suppress_native_search";
              }
              {
                expr = "fn suppress_native_search(turn: &TurnContext, apps_enabled: bool) -> bool { turn.config.use_search_mcp == Some(true) && apps_enabled && turn .config .features .required_value(Feature::StandaloneWebSearch) != Some(true) }";
                what = "when a Search MCP thread loses both web.run and hosted web_search";
              }
            ];
          in
          pkgs.runCommandLocal "codex-web-run-contract-check" { passthru.runtimeCheck = true; } ''
            failed=0
            fail() {
              echo "FAIL (codex ${codexPkg.version}): $1" >&2
              failed=1
            }
            # The Bad3r/codex release carries the local-command patch in its source.
            grep -qF CODEX_WEB_RUN_COMMAND ${src}/ext/web-search/src/tool.rs \
              || fail "the codex source does not read CODEX_WEB_RUN_COMMAND, which home.nix sets, so web.run would call OpenAI's alpha/search"
            # Without the image part, a PDF screenshot would answer as taken and carry no image.
            grep -qsF ImageSearchOutput ${src}/ext/web-search/src/image_output.rs \
              || fail "the codex source does not pass a web.run answer's images to the model, which kagi-search-webrun's PDF screenshots rely on"
            ${lib.concatStrings (
              lib.mapAttrsToList (file: hash: ''
                got=$(sha256sum ${src}/${file} | cut -d' ' -f1) || got=missing
                [ "$got" = ${hash} ] || fail "${file} changed upstream (sha256 $got); recheck kagi-search-webrun against it, then update the pin"
              '') pinned
            )}
            ${lib.concatMapStrings (
              { file, needle }:
              ''
                grep -qF -- ${lib.escapeShellArg needle} ${src}/${file} \
                  || fail "${file} no longer has '${needle}'; Codex may now offer OpenAI's hosted web_search beside or instead of web.run"
              ''
            ) required}
            plan=$(tr -s ' \n' ' ' < ${src}/core/src/tools/spec_plan.rs || true)
            [ -n "$plan" ] || fail "core/src/tools/spec_plan.rs is missing or empty; find where Codex now decides between hosted web_search and web.run"
            ${lib.concatMapStrings (
              { expr, what }:
              ''
                grep -qF -- ${lib.escapeShellArg expr} <<<"$plan" \
                  || fail "core/src/tools/spec_plan.rs changed ${what}; recheck hosted web_search and web.run, then update its expressions entry"
              ''
            ) expressions}
            [ "$failed" = 0 ]
            touch "$out"
          '';

        "codex/notify" =
          pkgs.runCommandLocal "codex-notify-check"
            {
              passthru.runtimeCheck = true;
              nativeBuildInputs = [ pkgs.jq ];
            }
            ''
              filter=${codexNotify.filter}
              title_prefix=${lib.escapeShellArg codexNotify.titlePrefix}
              title_request=${
                lib.escapeShellArg (
                  builtins.toJSON {
                    type = "agent-turn-complete";
                    input-messages = [ "${codexNotify.titlePrefix} for: fix it" ];
                    last-assistant-message = "Fix CI";
                  }
                )
              }
              codex_src=${codexPkg.src}
              codex_version=${codexPkg.version}

              expect() {
                local got
                got=$(jq -r -f "$filter" <<<"$1")
                if [ "$got" != "$2" ]; then
                  printf 'FAIL: %s\nexpected: %s\ngot: %s\n' "$1" "$2" "$got" >&2
                  exit 1
                fi
              }
              grep -qF "$title_prefix" "$codex_src"/codex-rs/tui/src/app/thread_title.rs || {
                echo "FAIL: codex $codex_version thread_title.rs lacks the notify filter's title prefix" >&2
                exit 1
              }
              expect "$title_request" ""
              expect '{"type":"agent-turn-complete","last-assistant-message":"a < b & c","cwd":"/w/<x>&y/"}' \
                "summary='Codex · <x>&y' body='a &lt; b &amp; c'"
              expect '{"type":"agent-turn-complete","last-assistant-message":" \n","cwd":"/w/r"}' "summary='Codex · r' body='Turn complete'"
              expect '{"type":"approval-requested","cwd":"/w/r"}' "summary='Codex' body='Event: approval-requested'"
              long=$(printf '%0250d' 0 | tr 0 x)
              clipped="''${long:0:199}…"
              expect "{\"type\":\"agent-turn-complete\",\"last-assistant-message\":\"$long\"}" "summary='Codex' body='$clipped'"
              touch "$out"
            '';

        # What `rm` and `rip` accept outside the sandbox.
        "codex/trash-shims" =
          pkgs.runCommandLocal "codex-trash-shims-check"
            {
              passthru.runtimeCheck = true;
              nativeBuildInputs = [
                codexPkg
                pkgs.jq
              ];
            }
            ''
              bash_wrapper=${lib.getExe execPolicy.codexBashWrapper}
              rules=${execPolicy.execPolicyManagedRulesFile}

              export HOME="$TMPDIR/home" CODEX_HOME="$TMPDIR/home"
              mkdir -p "$HOME" data/projects/repo data/other
              [ "$PWD" = /build ] || { echo "FAIL: built in $PWD, not /build" >&2; exit 1; }
              fail() { echo "FAIL: $1" >&2; exit 1; }
              run() { "$bash_wrapper" -c "$1" 2>>err; }

              ln -s /build/data link
              # Through this link, data/deep/../projects is another folder to the kernel.
              mkdir -p elsewhere/deep elsewhere/projects
              ln -s /build/elsewhere/deep data/deep
              for name in rm rip; do
                for operand in data/projects /build/data/projects/ data/other/../projects data/deep/../projects link/projects data; do
                  if run "$name -rf $operand"; then fail "$name moved $operand"; fi
                  [ -d data/projects/repo ] || fail "$name moved $operand and reported an error"
                done
                mkdir -p data/projects/old
                run "$name -rf data/projects/old" || fail "$name refused a folder below"
                [ ! -e data/projects/old ] || fail "$name left a folder below"
              done
              ln -s /build/data/projects to-projects
              run "rip to-projects" || fail "rip refused a link"
              [ ! -L to-projects ] && [ -d data/projects ] || fail "rip followed a link"

              for option in -u --unbury --graveyard --graveyard=x --empty-trash -s; do
                if run "rip $option data/other"; then fail "rip accepted $option"; fi
                [ -d data/other ] || fail "rip $option moved the operand"
              done

              decision() {
                codex execpolicy check --resolve-host-executables                   --rules "$rules" "$@" | jq -r '.decision // "none"'
              }
              [ "$(decision rip x)" = allow ] || fail "rip is not allowed"
              for path in /build/data/projects/rip /run/current-system/sw/bin/rip; do
                [ "$(decision "$path" x)" = none ] || fail "$path runs outside the sandbox"
              done
              touch "$out"
            '';

        # An allowed name must not cover a file that a sandboxed command can write.
        "codex/exec-policy-paths" =
          pkgs.runCommandLocal "codex-exec-policy-paths-check"
            {
              passthru.runtimeCheck = true;
              nativeBuildInputs = [
                codexPkg
                pkgs.jq
              ];
            }
            ''
              rules=${execPolicy.execPolicyManagedRulesFile}

              export HOME="$TMPDIR/home" CODEX_HOME="$TMPDIR/home"
              mkdir -p "$HOME"
              decision() {
                codex execpolicy check --resolve-host-executables --rules "$rules" "$@" \
                  | jq -r '.decision // "none"'
              }
              names=$(sed -nE 's/^prefix_rule\(pattern=\["([^"/]+)"\], decision="allow".*/\1/p' "$rules")
              grep -qx cat <<<"$names" || { echo "FAIL: found no allow rule for cat" >&2; exit 1; }
              for name in $names; do
                if [ "$(decision "$name" x)" != allow ]; then
                  echo "FAIL: $name is not allowed" >&2
                  exit 1
                fi
                if [ "$(decision "/data/projects/$name" x)" != none ]; then
                  echo "FAIL: /data/projects/$name runs outside the sandbox" >&2
                  exit 1
                fi
              done
              for path in /run/current-system/sw/bin/cat /etc/profiles/per-user/codex-config-check/bin/eza; do
                [ "$(decision "$path" x)" = allow ] || {
                  echo "FAIL: $path is not allowed" >&2
                  exit 1
                }
              done
              touch "$out"
            '';

        "codex/config" = configCheck;
        "codex/browser-cache" =
          pkgs.runCommandLocal "codex-browser-cache-check" { passthru.runtimeCheck = true; }
            ''
              ${pkgs.python314.interpreter} -I ${browserCacheTest}
              touch "$out"
            '';

        # Fails when the settings would let Codex send telemetry to OpenAI, with
        # local telemetry on or off. Codex defaults analytics events and Statsig
        # metrics (ab.chatgpt.com) on and uploads /feedback reports to OpenAI's
        # Sentry. Not yet covered: with local exporters on, the turn-cost worker
        # posts thread and turn IDs to OpenAI until the Bad3r/codex gate ships.
        "codex/no-openai-telemetry" =
          let
            isLoopback =
              exporter:
              exporter == "none"
              || (
                lib.isAttrs exporter
                && exporter != { }
                && lib.all (
                  kind:
                  lib.elem kind [
                    "otlp-http"
                    "otlp-grpc"
                  ]
                ) (lib.attrNames exporter)
                && lib.all (
                  e: builtins.match "https?://(127\\.0\\.0\\.1|localhost|\\[::1])(:[0-9]+)?(/.*)?" e.endpoint != null
                ) (lib.attrValues exporter)
              );
            leaks =
              { name, settings }:
              map (rule: "${name}: ${rule.why}") (
                lib.filter (rule: rule.leaks) (
                  [
                    {
                      leaks = settings.analytics.enabled or true;
                      why = "analytics.enabled is not false, so analytics events, and Statsig metrics when metrics_exporter is unset, reach OpenAI";
                    }
                    {
                      leaks = settings.features.backend_first_thread_delete or true;
                      why = "features.backend_first_thread_delete must be false to keep local thread deletion receipts off";
                    }
                    {
                      leaks = settings.feedback.enabled or true;
                      why = "feedback.enabled is not false, so /feedback uploads to OpenAI's Sentry";
                    }
                    {
                      leaks = settings.features.guardianv2_decisions_comparison or true;
                      why = "features.guardianv2_decisions_comparison is not false, so Guardian evidence goes to api.openai.com";
                    }
                    {
                      leaks = settings.features.statsig_gates or true;
                      why = "features.statsig_gates is not false; a build with a Statsig client key would fetch gates from OpenAI";
                    }
                  ]
                  # Codex reads an unset metrics_exporter as Statsig.
                  ++
                    map
                      (key: {
                        leaks = !isLoopback (settings.otel.${key} or null);
                        why = "otel.${key} is unset or not a loopback collector";
                      })
                      [
                        "exporter"
                        "trace_exporter"
                        "metrics_exporter"
                      ]
                )
              );
            problems = lib.concatMap leaks telemetryStates;
            src = "${codexPkg.src}/codex-rs";
            # Every non-test source file that names an OpenAI telemetry endpoint.
            endpointPattern = "ab\\.chatgpt\\.com|analytics-events|sentry\\.io|statsig/bootstrap|turn-costs|thread-estimates|/v1/decisions";
            # core/src/statsig.rs's statsig_key, whitespace squeezed: the Statsig client starts
            # only with features.statsig_gates on and a build-time client key.
            statsigKey = ''fn statsig_key(&self) -> Option<String> { if !self.features.enabled(Feature::StatsigGates) { return None; } option_env!("CODEX_BUNDLED_STATSIG_CLIENT_KEY") .filter(|key| !key.is_empty()) .map(str::to_owned) }'';
            endpointFiles = [
              "analytics/src/client.rs"
              "app-server/src/turn_cost_worker.rs"
              "backend-client/src/client.rs"
              "backend-client/src/client/chatgpt_turn_cost.rs"
              "backend-client/src/client/statsig.rs"
              "backend-client/src/client/turn_usage.rs"
              "ext/guardian-v2/src/async_scorer/decisions.rs"
              "ext/guardian-v2/src/async_scorer/startup.rs"
              "feedback/src/lib.rs"
              "otel/src/config.rs"
              "statsig/src/evaluations.rs"
            ];
          in
          if problems != [ ] then
            throw "codex/no-openai-telemetry:\n${lib.concatStringsSep "\n" problems}"
          else
            pkgs.runCommandLocal "codex-no-openai-telemetry-check" { passthru.runtimeCheck = true; } ''
              codex_version=${codexPkg.version}
              src=${src}
              statsig_key=${lib.escapeShellArg statsigKey}
              endpoint_pattern=${lib.escapeShellArg endpointPattern}
              endpoint_files=${lib.escapeShellArg (lib.concatStringsSep "\n" (lib.sort lib.lessThan endpointFiles))}

              failed=0
              fail() {
                echo "FAIL (codex $codex_version): $1" >&2
                failed=1
              }
              grep -qF '(analytics_enabled != Some(false)).then(' "$src"/analytics/src/client.rs \
                || fail "analytics/src/client.rs no longer gates analytics events on analytics.enabled"
              statsig=$(tr -s ' \n' ' ' < "$src"/core/src/statsig.rs || true)
              [ -n "$statsig" ] || fail "core/src/statsig.rs is missing or empty; find what now gates the Statsig client"
              grep -qF -- "$statsig_key" <<<"$statsig" \
                || fail "core/src/statsig.rs changed statsig_key; recheck what keeps the Statsig client from starting, then update statsigKey"
              found=$(cd "$src" && grep -rlE --include='*.rs' "$endpoint_pattern" . \
                | sed 's|^\./||' | grep -vE '(^|/)tests?(/|\.rs$)|_tests?\.rs$' | LC_ALL=C sort || true)
              [ "$found" = "$endpoint_files" ] \
                || fail "the files naming OpenAI telemetry endpoints changed; audit what each sends and which setting stops it, then update endpointFiles. Found: $(tr "\n" " " <<<"$found")"
              [ "$failed" = 0 ]
              touch "$out"
            '';
      }
      // lib.optionalAttrs telemetry.enabled {
        "codex/telemetry-collector" =
          pkgs.runCommandLocal "codex-telemetry-collector-check" { passthru.runtimeCheck = true; }
            ''
              STATE_DIRECTORY="$TMPDIR" ${lib.getExe pkgs.opentelemetry-collector-contrib} validate \
                --config=${telemetry.collectorConfigFile}
              ${lib.getExe pkgs.python314} ${telemetryCheck}
              touch "$out"
            '';
      };
    };
}
