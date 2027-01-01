/*
  Package: codex
  Description: Lightweight coding agent that runs in your terminal.
  Homepage: https://github.com/openai/codex
  Documentation: https://github.com/openai/codex/tree/main/docs
  Repository: https://github.com/openai/codex

  Summary:
    * Provides an interactive TUI that orchestrates code edits, tests, and tooling via OpenAI Codex with sandboxed execution and approvals.
    * Supports non-interactive automation, session resume, Model Context Protocol servers, and configurable instructions through `config.toml` and `AGENTS.md`.

  Options:
    --cd <path>: Set the working directory Codex should operate in before executing tasks.
    --profile <name>: Layer `$CODEX_HOME/<name>.config.toml` on top of the base user config for the session.
    --ask-for-approval <mode>: Override command approval policy.
    --sandbox <mode>: Override command sandbox policy.
    --strict-config: Reject unrecognized configuration fields.

  Notes:
    * MCP servers configured via flake.lib.agents.mcp (modules/agents/mcp.nix)
    * Skills configured via flake.lib.agents.skills (modules/agents/skills.nix)
    * User-level instructions generated via flake.lib.agents.systemPrompt
      (modules/agents/system-prompt.nix)
    * Private helpers: _default-settings.nix (settings catalog), _settings.nix
      (site policy and MCP composition), _features.nix (feature flags),
      _env.nix (process environment), _wrapper.nix (runtime config merge),
      _telemetry.nix (OTLP exporters and the local collector).
    * Installs the wrapper around programs.codex.extended.package (modules/agents/codex/nixos.nix), which comes from llm-agents.nix.
    * Config is split into four TOML files merged at launch by the codex wrapper:
      - config.base.toml: nix-managed base settings (read-only)
      - projects.nix.toml: nix-managed trusted project paths (read-only)
      - trusted-projects.toml: user-managed trusted project paths (mutable)
      - overrides.toml: optional user settings, merged last (mutable)
    * Execpolicy is separate from config.toml and is loaded from the rules/ directory under CODEX_HOME.
      The nix-managed layer is written to codex/rules/20-managed.rules.
    * ~/.config/Codex (capitalized) is the desktop app's Electron profile
      (modules/apps/chatgpt/nixos.nix), not CODEX_HOME.
    * CODEX_CLI_PATH follows the profile across switches. The desktop app-server
      uses the merged config for credential storage. Activation warns if the
      desktop app needs to refresh the bundled browser runtime.
    * Folders trusted in Codex are copied to ~/.config/codex/trusted-projects.toml
      before a rebuild of config.toml (codex_trust.py). To trust one by hand, add it there:
        [projects."/path/to/project"]
        trust_level = "trusted"
    * Dismissed notices and preferences that Codex saves to config.toml stay there
      across rebuilds unless an input sets the same key (codex_saved.py).
*/

{ config, inputs, ... }:
let
  vscode = config.flake.lib.vscodeDark2026.hex;
in
{
  flake.homeManagerModules.apps.codex =
    {
      osConfig,
      pkgs,
      config,
      lib,
      agents,
      ...
    }:
    let
      nixosEnabled = lib.attrByPath [ "programs" "codex" "extended" "enable" ] false osConfig;
      codexPkg = lib.attrByPath [ "programs" "codex" "extended" "package" ] pkgs.codex osConfig;
      homeDir = config.home.homeDirectory;
      configDir = "${config.xdg.configHome}/codex";
      codexEnv = import ./_env.nix;
      # web.run answered by the kagi-search emulator (the local-command patch in Bad3r/codex releases)
      webRunEnv.CODEX_WEB_RUN_COMMAND = "/run/current-system/sw/bin/kagi-search-webrun";
      telemetry = import ./_telemetry.nix { inherit pkgs; };

      sbxEnabled = agents.skills.sbx.enabledOn osConfig;

      execPolicy = import ./_exec-policy.nix {
        inherit lib pkgs;
        inherit (agents) scratchDir;
        inherit (codexSettings) ruledPaths;
        inherit (config.home) profileDirectory;
        sbx = if sbxEnabled then osConfig.programs.sbx.extended.finalPackage else null;
      };

      codexNotify = import ./_notify.nix {
        inherit pkgs;
        icon = config.lib.stylix.colors {
          template = builtins.readFile ../../stylix/icons/openai-blossom.svg.mustache;
          extension = ".svg";
        };
      };

      codexSettings = import ./_settings.nix {
        inherit (agents) scratchDir;
        inherit configDir;
        inherit (config.xdg) cacheHome;
        inherit (config.home) profileDirectory;
        inherit
          agents
          codexNotify
          homeDir
          lib
          osConfig
          pkgs
          telemetry
          ;
      };

      codexRuntime = import ./_wrapper.nix {
        extraEnv = webRunEnv;
        inherit
          configDir
          codexPkg
          homeDir
          lib
          pkgs
          ;
        inherit (agents) scratchDir;
        inherit (execPolicy) codexBashWrapper;
        inherit (codexSettings)
          baseSettings
          nixProjectSettings
          ;
      };

      codexInstructions = agents.systemPrompt.render {
        vars = {
          questionTool = "request_user_input";
          sbx = sbxEnabled;
        };
      };

      # Install every compiled skill that ships a Codex profile under
      # $CODEX_HOME/skills/<name> (~/.config/codex/skills/<name>), keyed off
      # the shared registry so new skills need no per-client wiring. Avoid
      # ~/.agents/skills/ because Antigravity CLI also scans that directory.
      codexSkillDirs = lib.mapAttrs' (
        name: skill: lib.nameValuePair "codex/skills/${name}" { source = (skill.codex pkgs).dir; }
      ) (lib.filterAttrs (_name: skill: skill ? codex && skill.enabledOn osConfig) agents.skills.list);
    in
    {
      config = lib.mkIf nixosEnabled {
        programs.codex = {
          enable = true;
          package = null; # Installed via wrapper below
          settings = lib.mkForce { }; # Config handled by merge workflow
          context = "";
        };

        home = {
          packages = [ codexRuntime.codexWrapped ];

          activation = {
            codex-browser-cache = lib.mkIf (codexSettings.baseSettings.mcp_servers ? node_repl) (
              lib.hm.dag.entryAfter [ "linkGeneration" "installPackages" ] ''
                pending=${lib.escapeShellArg "${configDir}/runtime/browser-cache-warning"}
                if ! run ${lib.getExe' pkgs.coreutils "timeout"} 10s \
                  ${pkgs.python314.interpreter} -I ${codexRuntime.browserCacheChecker codexRuntime.baseConfigFile (lib.getExe codexRuntime.codexWrapped)}; then
                  warnEcho ${lib.escapeShellArg codexRuntime.cacheWarning}
                  run mkdir -p "$pending" || warnEcho "Could not queue the Codex browser cache warning."
                elif [[ -d "$pending" ]]; then
                  run rmdir -- "$pending" || warnEcho "Could not clear the Codex browser cache warning."
                fi
              ''
            );

            # Seed user-managed trusted projects on first activation.
            codexTrustedProjectsSeed = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
              userProjects="${configDir}/trusted-projects.toml"
              if [ ! -f "$userProjects" ]; then
                cat > "$userProjects" << 'EOF'
              # User-managed trusted project paths for Codex.
              # Merged with nix-managed config on each codex launch.
              # Changes take effect immediately - no rebuild required.
              #
              # Format:
              # [projects."/path/to/project"]
              # trust_level = "trusted"
              EOF
              fi
            '';

            codexExecPolicySeed = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
              rulesDir="${configDir}/rules"
              defaultRules="$rulesDir/default.rules"

              run mkdir -p "$rulesDir"
              if [ ! -f "$defaultRules" ]; then
                cat > "$defaultRules" << 'EOF'
              # User-managed execpolicy amendments for Codex.
              # Runtime-approved command prefixes are appended here.
              EOF
              fi
            '';
          };

          sessionVariables =
            codexEnv.vars
            // webRunEnv
            // {
              CODEX_HOME = lib.mkDefault configDir;
              # The desktop app runs this codex instead of its bundled copy.
              CODEX_CLI_PATH = "${config.home.profileDirectory}/bin/codex";
            };
        };

        systemd.user.services.codex-telemetry = lib.mkIf telemetry.enabled {
          Unit.Description = "Local OpenTelemetry collector for Codex sessions";
          Service = {
            ExecStart = "${lib.getExe pkgs.opentelemetry-collector-contrib} --config=${telemetry.collectorConfigFile}";
            Restart = "on-failure";
            StateDirectory = "codex-telemetry";
            StateDirectoryMode = "0700";
            UMask = "0077";
            NoNewPrivileges = true;
            RestrictAddressFamilies = [
              "AF_UNIX"
              "AF_INET"
              "AF_INET6"
            ];
          };
          Install.WantedBy = [ "default.target" ];
        };

        xdg.configFile = {
          # Base config (nix-managed, read-only symlink to store)
          "codex/config.base.toml".source = codexRuntime.baseConfigFile;

          # Nix-managed trusted projects (read-only symlink to store)
          "codex/projects.nix.toml".source = codexRuntime.nixProjectsFile;

          # Nix-managed execpolicy rules (read-only symlink to store)
          "codex/rules/20-managed.rules".source = execPolicy.execPolicyManagedRulesFile;

          "codex/themes/base16-stylix.tmTheme".source = import ./_theme.nix {
            inherit
              config
              inputs
              pkgs
              vscode
              ;
          };

          # User-level Codex instructions under XDG config home
          "codex/AGENTS.md".text = codexInstructions;
        }
        # Skills (user-scoped, in $CODEX_HOME/skills/ / ~/.config/codex/skills/,
        # kept out of ~/.agents/skills/ which Antigravity CLI scans)
        // codexSkillDirs;
      };
    };
}
