/*
  Package: claude-code
  Description: Anthropic's Claude Code CLI for repository-aware conversations and code generation.
  Homepage: https://docs.anthropic.com/en/docs/claude-code/overview
  Documentation: https://docs.anthropic.com/en/docs/claude-code/overview
  Repository: https://github.com/anthropics/claude-code

  Notes:
    * MCP servers configured via flake.lib.agents.mcp (modules/agents/mcp.nix)
    * Agent skills configured via flake.lib.agents.skills (modules/agents/skills.nix)
    * User-level instructions generated via flake.lib.agents.systemPrompt
      (modules/agents/system-prompt.nix)
    * Optional Context7 API key can be provisioned via SOPS at `sops.secrets."context7/api-key"`
    * The shared plugin catalog supplies the per-client defaults and language servers.
      Host overrides live under programs.claude-code.extended.plugins.
    * claude.ai account connectors are off through disableClaudeAiConnectors in
      _permissions.nix, so every MCP server comes from the shared registry.
    * `enabledPlugins` keys end with `@<marketplace>`. The marketplace must be
      registered first: declaratively via extraKnownMarketplaces in
      _plugins.nix (as chrome-devtools-plugins is), or out of band in
      ~/.claude/plugins/known_marketplaces.json (as claude-plugins-official
      is, added once with
      `claude plugin marketplace add anthropics/claude-plugins-official`).
      `builtin` needs no registration; entries naming an unregistered
      marketplace are silently ignored.
    * marketplace/ is the nixos-local marketplace, registered from the store
      (_marketplace.nix). Its kagi-websearch plugin answers WebSearch with the
      kagi-search app (modules/apps/kagi-search.nix), and its browser-webfetch
      plugin answers WebFetch with the browser-fetch app
      (modules/apps/browser-fetch.nix), each through the current system
      profile, so a rebuilt app never leaves its plugin on a collected store
      path.
    * Data files in modules/agents/claude-code/, one per concern:
        _settings.nix          settings.json keys the next two files do not hold
        _plugins.nix           marketplaces and skill settings
        _permissions.nix       permissions and MCP server policy
        _hooks.nix             tool hooks from the shared registry (modules/agents/hooks.nix)
        _env.nix               environment variables
        _claude-json.nix       ~/.claude.json preferences
        _keybindings.nix       ~/.claude/keybindings.json
        _theme.nix             ~/.claude/themes/<slug>.json, the `theme` in _settings.nix
        _agents.nix            ~/.claude/agents/<name>.md custom agent definitions
      Plumbing: _activation.nix (jq merge, optional bun install),
      _patched.nix (the pinned package with the REPL wall clock patch of
      repl-wall-clock.py and the gates of telemetry-gates.py; _activation.nix
      applies both to a bun install),
      _wrap-flags.nix (wrapper env flags shared by nixos.nix and checks.nix),
      and _launcher.nix (launcher environment and binary selection).
*/

{ config, ... }:
let
  vscode = config.flake.lib.vscodeDark2026.hex;
in
{
  flake.homeManagerModules.apps."claude-code" =
    {
      config,
      osConfig,
      lib,
      pkgs,
      agents,
      ...
    }:
    let
      nixosEnabled = lib.attrByPath [ "programs" "claude-code" "extended" "enable" ] false osConfig;
      claudePkg = lib.attrByPath [
        "programs"
        "claude-code"
        "extended"
        "package"
      ] pkgs.claude-code osConfig;
      installMethods = lib.attrByPath [ "programs" "claude-code" "extended" "installMethods" ] {
        nix.enable = false;
        bun.enable = false;
      } osConfig;

      filter = osConfig.programs.claude-code.extended.requestFilter;
      filterUnit = if filter.enable then "claude-code-filter" else null;
      filterService = import ../_request-filter.nix {
        inherit lib pkgs;
        name = filterUnit;
        inherit (filter) port;
        hosts = [
          "api.anthropic.com"
          "mcp-proxy.anthropic.com"
          "claude.ai"
          "claude.com"
          "platform.claude.com"
          # Error reports.
          "browser-intake-us5-datadoghq.com"
          "http-intake.logs.us5.datadoghq.com"
        ];
        # _env.nix already turns telemetry off; the rest stops a session that ignores it.
        refusedPaths = [
          "/device_check_token$"
          # Feature flags, requested with the device and session ids. An accepted empty answer
          # could replace the saved flags.
          "^/api/eval(-authed)?(/|$)"
        ];
        discardedPaths = [
          "^/api/event_logging(/|$)"
          "^/api/claude_code/metrics(/|$)"
          # Datadog's intake.
          "^/api/v2/(logs|rum)(/|$)"
        ];
      };
      filterProxy = "http://127.0.0.1:${toString filter.port}";
      filterBypass = "localhost,127.0.0.1,::1,.local";
      # Both cases, because Claude Code reads the lowercase name first.
      filterEnv = lib.optionalAttrs filter.enable {
        HTTPS_PROXY = filterProxy;
        https_proxy = filterProxy;
        NO_PROXY = filterBypass;
        no_proxy = filterBypass;
        NODE_EXTRA_CA_CERTS = "${config.xdg.stateHome}/${filterUnit}/root.pem";
      };

      claudeEnv = import ./_env.nix;
      themeSlug = lib.removePrefix "custom:" (import ./_settings.nix).theme;
      claudeTheme = import ./_theme.nix {
        inherit lib vscode;
        colors = config.lib.stylix.colors.withHashtag;
      };
      sbxEnabled = agents.skills.sbx.enabledOn osConfig;
      registryClaudeSkills = lib.filterAttrs (
        _name: skill: skill ? claude && skill.enabledOn osConfig
      ) agents.skills.list;

      # MCP servers via compiled agents.mcp client profile
      mcpServers = lib.mapAttrs (
        _: server:
        if filter.enable && server ? command then
          server
          // {
            command = "${claudeRuntime.unfiltered}";
            args = [ server.command ] ++ server.args or [ ];
          }
        else
          server
      ) (agents.mcp.clients.claude.servers { inherit pkgs osConfig; });

      # Merges parts that must not declare the same top-level key.
      mergeParts =
        parts:
        let
          names = lib.concatMap lib.attrNames parts;
          duplicates = lib.unique (lib.filter (name: lib.count (n: n == name) names > 1) names);
        in
        assert lib.assertMsg (
          duplicates == [ ]
        ) "claude-code: ${lib.concatStringsSep ", " duplicates} declared by more than one settings part";
        lib.foldl' (acc: part: acc // part) { } parts;

      plugins = import ./_plugins.nix;
      enabledPlugins = osConfig.programs.claude-code.extended.plugins;
      localPluginKeys = lib.filter (lib.hasSuffix "@nixos-local") (lib.attrNames enabledPlugins);
      kagiWebsearch = enabledPlugins."kagi-websearch@nixos-local" or false;
      # A nixos-local plugin's app joins pkgs only while the plugin is enabled.
      localMarketplace = import ./_marketplace.nix {
        inherit lib pkgs;
        inherit osConfig;
        commandDir = "${config.home.homeDirectory}/${pluginCommandDir}";
      };
      pluginCommandDir = ".local/libexec/claude-code";
      pluginCommands = lib.mapAttrs' (
        _: app:
        let
          name = app.package.meta.mainProgram;
        in
        lib.nameValuePair "${pluginCommandDir}/${name}" {
          source = pkgs.writeShellScript name ''
            exec ${claudeRuntime.unfiltered} /run/current-system/sw/bin/${name} "$@"
          '';
        }
      ) localMarketplace.apps;
      websearchCheck = import ./_websearch-check.nix {
        inherit lib pkgs;
        plugin = builtins.path {
          path = ./marketplace/kagi-websearch;
          name = "claude-code-kagi-websearch";
        };
      };

      settingsJson = mergeParts [
        (import ./_settings.nix)
        (
          plugins
          // {
            inherit enabledPlugins;
            # Registered while any of its plugins is enabled.
            extraKnownMarketplaces =
              plugins.extraKnownMarketplaces
              // lib.optionalAttrs (lib.any (key: enabledPlugins.${key}) localPluginKeys) {
                nixos-local.source = {
                  source = "directory";
                  path = "${localMarketplace.marketplace}";
                };
              };
          }
        )
        (import ./_permissions.nix {
          inherit (agents) scratchDir;
          sbx = sbxEnabled;
          mcpAutoApproved = agents.mcp.clients.claude.autoApproved osConfig;
        })
        (import ./_hooks.nix { inherit agents pkgs; })
        {
          env = builtins.removeAttrs claudeEnv.vars claudeEnv.callerOverridable // claudeRuntime.sessionEnv;
        }
      ];
      claudeJson = mergeParts [
        (import ./_claude-json.nix)
        { inherit mcpServers; }
      ];
      claudeSettingsFile = pkgs.writeText "claude-settings.json" (builtins.toJSON settingsJson);
      claudeJsonConfigFile = pkgs.writeText "claude-json-config.json" (builtins.toJSON claudeJson);

      # The top-level keys this switch writes; the next switch deletes any it
      # no longer declares.
      stateFile = pkgs.writeText "claude-nix-managed.json" (
        builtins.toJSON {
          version = 1;
          settings = lib.attrNames settingsJson;
          claudeJson = lib.attrNames (builtins.removeAttrs claudeJson [ "mcpServers" ]);
          mcpServers = lib.attrNames mcpServers;
        }
      );

      bunInstallDir = "${config.xdg.dataHome}/bun";

      # Home-relative directory of the claude launcher.
      launcherRelDir = ".local/bin";
      launcherDir = "${config.home.homeDirectory}/${launcherRelDir}";

      # Each attribute renders to ~/.claude/agents/<name>.md: `prompt` is the
      # body, every other key a frontmatter field (JSON values are valid YAML).
      claudeAgentFiles = lib.mapAttrs' (
        name: agent:
        let
          frontmatter = builtins.removeAttrs agent [ "prompt" ] // {
            inherit name;
          };
        in
        lib.nameValuePair ".claude/agents/${name}.md" {
          text = ''
            ---
            ${lib.concatStringsSep "\n" (
              lib.mapAttrsToList (key: value: "${key}: ${builtins.toJSON value}") frontmatter
            )}
            ---

            ${agent.prompt}'';
        }
      ) (import ./_agents.nix);
      configuredExternalBinary = lib.attrByPath [
        "programs"
        "claude-code"
        "extended"
        "externalBinary"
      ] null osConfig;
      externalBinary =
        if configuredExternalBinary == null then
          "${bunInstallDir}/bin/claude"
        else
          configuredExternalBinary;

      activationResult = import ./_activation.nix {
        inherit
          lib
          pkgs
          osConfig
          config
          stateFile
          claudeSettingsFile
          claudeJsonConfigFile
          filterUnit
          ;
      };
      flagCache = import ./_flag-cache.nix { inherit lib pkgs; };
      activation =
        activationResult.activation
        // {
          # A failed refresh keeps the flags already cached.
          claudeCodeRefreshFlags =
            lib.hm.dag.entryAfter
              (
                [
                  "writeBoundary"
                  "claudeCodeSetup"
                ]
                ++ lib.optional installMethods.bun.enable "installClaudeCodeViaBun"
              )
              ''
                run ${lib.getExe flagCache.refreshFlags} ${lib.escapeShellArg claudeRuntime.target} \
                  || echo "warning: claudeCodeRefreshFlags: feature flags not refreshed (see error above)" >&2
              '';
        }
        // lib.optionalAttrs kagiWebsearch {
          claudeCodeWebsearchCheck =
            lib.hm.dag.entryAfter
              ([ "writeBoundary" ] ++ lib.optional installMethods.bun.enable "installClaudeCodeViaBun")
              ''
                run ${lib.getExe websearchCheck} ${lib.escapeShellArg claudeRuntime.target} \
                  || echo "warning: kagi-websearch: the Claude Code check did not run" >&2
              '';
        };

      claudeRuntime = import ./_launcher.nix {
        inherit
          lib
          pkgs
          claudePkg
          bunInstallDir
          externalBinary
          installMethods
          launcherDir
          filterEnv
          filterUnit
          ;
        inherit (agents) scratchDir;
      };

      claudeInstructions = agents.systemPrompt.render {
        vars = {
          questionTool = "AskUserQuestion";
          sbx = sbxEnabled;
        };
        sectionAdditions.toolsAndEnvironment = lib.optionalString osConfig.programs.browser-fetch.extended.enable ''
          - `WebFetch` returns a model's reading of a page. For the page's HTML, or for
            JSON and other text unconverted, run `browser-fetch --raw <url>`. To cite
            lines or follow links by number, run `browser-fetch --lines --json <url>`.
        '';
      };

      # Install every compiled skill that ships a Claude profile at
      # ~/.claude/skills/<name>/SKILL.md, keyed off the shared registry so new
      # skills need no per-client wiring here.
      claudeSkillFiles = lib.mapAttrs' (
        name: skill: lib.nameValuePair ".claude/skills/${name}/SKILL.md" { text = skill.claude; }
      ) registryClaudeSkills;
    in
    {
      config = lib.mkIf nixosEnabled {
        assertions = [
          {
            assertion = !(claudeEnv.vars ? CLAUDE_CODE_SHELL);
            message = "modules/agents/claude-code/_env.nix sets CLAUDE_CODE_SHELL, which _launcher.nix points at the controlled bash for the launcher and settings.json; another value would bypass the rm shim.";
          }
          {
            assertion = builtins.intersectAttrs filterEnv claudeEnv.vars == { };
            message = "modules/agents/claude-code/_env.nix sets ${lib.concatStringsSep ", " (lib.attrNames (builtins.intersectAttrs filterEnv claudeEnv.vars))}, which the local filter replaces while programs.claude-code.extended.requestFilter is enabled.";
          }
        ];

        systemd.user.services = lib.mkIf filter.enable {
          ${filterUnit} = {
            Unit.Description = "Local request filter for Claude Code";
            Service = filterService.serviceConfig;
            Install.WantedBy = [ "default.target" ];
          };
        };

        home = {
          file = {
            ".claude/CLAUDE.md".text = claudeInstructions;

            ".claude/keybindings.json".text = builtins.toJSON (import ./_keybindings.nix);

            ".claude/themes/${themeSlug}.json".text = builtins.toJSON claudeTheme;

            "${launcherRelDir}/claude" = {
              source = lib.getExe claudeRuntime.claudeWrapped;
              executable = true;
            };
          }
          // pluginCommands
          // claudeSkillFiles
          // claudeAgentFiles;

          inherit activation;

          # bun puts its global bin on home.sessionPath; mkBefore orders
          # ~/.local/bin ahead of it so the wrapper shadows a bun-global claude.
          sessionPath = lib.mkBefore [ launcherDir ];

          # Reaches a bun binary run outside the launcher.
          sessionVariables = claudeEnv.vars;
        };
      };
    };
}
