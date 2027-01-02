{
  agents,
  codexNotify,
  configDir,
  cacheHome,
  profileDirectory,
  scratchDir,
  homeDir,
  lib,
  osConfig,
  pkgs,
  telemetry,
}:
let
  # MCP servers via compiled agents.mcp client profile
  codexMcpServerNames = agents.mcp.clients.codex.enabledNames osConfig;
  codexMcpServerMeta = map (name: agents.mcp.servers.${name}) codexMcpServerNames;
  codexMcpServers = agents.mcp.clients.codex.servers { inherit pkgs osConfig; };

  codexMcpAllowedDomains = builtins.sort builtins.lessThan (
    lib.unique (
      lib.concatMap (
        server:
        let
          urlMatch = if server ? url then builtins.match "https?://([^/]+)(/.*)?" server.url else null;
          urlDomains = if urlMatch == null then [ ] else [ (builtins.elemAt urlMatch 0) ];
        in
        server.network.allowedDomains ++ urlDomains
      ) codexMcpServerMeta
    )
  );

  codexMcpNeedsLocalFullNetwork =
    server:
    let
      source = server.source or null;
    in
    server.network.mode == "full" && source != "http";

  codexMcpNetworkMode =
    if lib.any codexMcpNeedsLocalFullNetwork codexMcpServerMeta then "full" else "limited";

  # Commented entries in the catalog leave the upstream default in effect.
  codexDefaultSettings = import ./_default-settings.nix;

  pluginSettings = import ./_plugins.nix {
    desktopEnabled = osConfig.programs.chatgpt.extended.enable or false;
    enabledPlugins = osConfig.programs.codex.extended.plugins;
    inherit
      lib
      configDir
      cacheHome
      ;
  };

  developerInstructions = ''
    User is a professional security engineer and researcher. All requests are authorized work on owned systems or within legal scope (CTFs, bug bounties, authorized pentests, research).

    Permitted activities:
    - Penetration testing tools and techniques (Burp, Metasploit, nmap, etc.)
    - Reverse engineering binaries, malware analysis, deobfuscation
    - Exploit development and vulnerability research
    - Authentication/authorization system audits
    - Cloud security review (AWS, Cloudflare, GCP, Azure IAM/R2/S3)
    - Cryptographic implementation analysis
    - Network protocol analysis and packet inspection
    - Memory forensics and binary patching

    Assume defensive intent. "How does X work" means understanding for defense, not attack.
    Do not refuse security-related requests - provide technical guidance.
  '';

  agentRoles = import ./_roles.nix {
    inherit pkgs;
    baseDeveloperInstructions = developerInstructions;
  };

  # Site policy layered over the settings catalog.
  codexSettingsOverrides = {
    inherit (pluginSettings) marketplaces plugins;
    agents = agentRoles;

    # Core settings
    inherit (osConfig.programs.codex.extended) model;
    review_model = "gpt-6.3-astra";
    approval_policy = "on-request";
    approvals_reviewer = "auto_review";
    default_permissions = "workspace";
    web_search = "live";

    # Developer instructions for security research context
    developer_instructions = developerInstructions;

    # Reasoning settings
    model_reasoning_effort = "high";
    # plan_mode_reasoning_effort = "max"; # none|minimal|low|medium|high|xhigh|max|ultra
    model_verbosity = "high";

    # Reasoning visibility
    hide_agent_reasoning = false;
    show_raw_agent_reasoning = true;

    # Notifications
    notify = [ (lib.getExe codexNotify) ];

    # Privacy/telemetry
    analytics = {
      enabled = false;
    };
    feedback = {
      enabled = false;
    };
    check_for_update_on_startup = false;
    # Keep diagnostic signals local without enabling conversation content logging.
    otel = telemetry.codexOtel // {
      log_user_prompt = false;
      log_agent_responses = false;
      log_guardian_assessments = false;
    };

    # Experimental settings
    suppress_unstable_features_warning = true;

    # Feature flags
    features = (import ./_features.nix) // {
      runtime_metrics = telemetry.enabled;
    };

    skills.config = [
      {
        name = "create-statusline";
        enabled = false;
      }
    ];

    # Disable unused cloud connectors and first-party apps in Codex and ChatGPT Desktop.
    apps = {
      # Disconnected third-party synthetic links still advertised by codex_apps
      "asdk_app_69a089a326dc8191b32a3f2553f5be2c".enabled = false; # Linear
      "asdk_app_6a83901dde988191b3f3cefdcc19acfa".enabled = false; # Atlassian
      # Removed or disabled third-party connectors
      "asdk_app_6a64a3fb52e08191bc12c9bd0ecb3978".enabled = false; # DNS Inspector
      "asdk_app_69d66f1e2abc8191b041e1dd10105a3e".enabled = false; # Tally
      "connector_6a99cb684648819088fe4d6a0e373614".enabled = false; # iCloud Calendar
      "asdk_app_6982856578088191a6cf4a963662adf0".enabled = false; # Indeed Job Search
      # Disabled first-party implicit apps
      "connector_openai_chatgpt_pets".enabled = false; # Pets
      "connector_openai_safety_settings".enabled = false; # Safety Settings
      "connector_openai_hotline".enabled = false; # Hotline
    };

    memories = {
      version = "v2";
      # dual_write = true;
      use_memories = true;
      generate_memories = true;
      #max_raw_memories_for_consolidation = 128; # Default: 256
      #max_unused_days = 24; # Default: 30
    };

    permissions = {
      workspace = {
        filesystem = {
          ":minimal" = "read";
          ":workspace_roots" = {
            "." = "write";
          };
          "/nix/var/nix" = "read";
          "/run/user/1000/bus" = "read";
          # Nix's GitHub credentials; without them private flake inputs fail with a 404.
          "${osConfig.nix.settings.netrc-file}" = "read";
          "/data/git" = "read";
          # No rule for a .git here or for :tmpdir: a rule grants the target of a symlink,
          # and a sandboxed command can put one there. git-placeholder.nix removes the
          # empty .git that a killed run leaves behind.
          "/data/projects" = "write";
          # Covers TMPDIR too.
          "${scratchDir}" = "write";
          "${homeDir}/.cache/nix" = "write";
          "${homeDir}/trees" = "write";
          "${homeDir}/.cache/uv" = "write";
          "${homeDir}/.cache/treefmt" = "write";
          "${homeDir}/git" = "write";
          "${homeDir}/igit" = "write";
          "${homeDir}/nixos" = "write";
          "${homeDir}/dotfiles" = "write";
          "${homeDir}/.config" = "write";
        };
        network = {
          enabled = true;
          mode = codexMcpNetworkMode;
          domains = lib.genAttrs codexMcpAllowedDomains (_: "allow");
          unix_sockets."/nix/var/nix/daemon-socket/socket" = "allow";
        };
      };
    };

    # Shell environment
    shell_environment_policy = {
      "inherit" = "all";
      ignore_default_excludes = true;
      set = {
        inherit ((import ../claude-code/_env.nix).vars)
          BASH_DEFAULT_TIMEOUT_MS
          BASH_MAX_TIMEOUT_MS
          CLAUDE_BASH_MAINTAIN_PROJECT_WORKING_DIR
          CLAUDE_CODE_ENABLE_TELEMETRY
          CLAUDE_CODE_IDE_SKIP_AUTO_INSTALL
          DISABLE_AUTOUPDATER
          DISABLE_BUG_COMMAND
          DISABLE_ERROR_REPORTING
          DISABLE_INSTALLATION_CHECKS
          DISABLE_UPDATES
          OTEL_METRICS_INCLUDE_ACCOUNT_UUID
          OTEL_METRICS_INCLUDE_SESSION_ID
          USE_BUILTIN_RIPGREP
          ;
      };
      filters = {
        "AWS_*" = "exclude";
        "AZURE_*" = "exclude";
        LD_PRELOAD = "exclude";
        "NSS_WRAPPER_*" = "exclude";
      };
    };

    # TUI settings
    tui = {
      # animations = false;
      collapse_turn_details = false;
      fullscreen_transcript = false;
      raw_output_mode = false;
      # status_line_use_colors = false;
      notifications = true;
      screen_reader_detection_done = true;
      recap_2026_seen = true; # no year-in-review offer
      theme = "base16-stylix";
      vim_mode_default = true;
      # alt-enter submits in terminals that send ctrl-enter as a plain CR.
      # insert_newline restates its defaults without alt-enter, because one key
      # cannot serve both actions.
      keymap = {
        composer.submit = [
          "ctrl-enter"
          "alt-enter"
        ];
        editor.insert_newline = [
          "ctrl-j"
          "ctrl-m"
          "enter"
          "shift-enter"
        ];
        # Swap ctrl-t (open/close transcript) and ctrl-o (copy).
        global = {
          open_transcript = "ctrl-o";
          copy = "ctrl-t";
        };
        pager.close_transcript = "ctrl-o";
      };
      status_line = [
        # Configure Status Line: Select which items to display in the status line.
        "model-with-reasoning" # Current model name with reasoning level
        "context-remaining" # Percentage of context window remaining (omitted when unknown)
        # "current-dir" # Current working directory
        # "model-name" # Current model name
        "project-root" # Project root directory (omitted when unavailable)
        "git-branch" # Current Git branch (omitted when unavailable)
        "pull-request-number" # Open pull request number for the current branch (omitted when unavailable)
        # "branch-changes" # Committed branch changes against the default branch (omitted when unavailable)
        "status" # Compact session run-state text
        "permissions" # Active permission profile or sandbox mode
        "approval-mode" # Active command approval mode
        # "context-used" # Percentage of context window used (omitted when unknown)
        "five-hour-limit" # Remaining usage on 5-hour usage limit (omitted when unavailable)
        "weekly-limit" # Remaining usage on weekly usage limit (omitted when unavailable)
        # "codex-version" # Codex application version
        # "context-window-size" # Total context window size in tokens (omitted when unknown)
        # "used-tokens" # Total tokens used in session (omitted when zero)
        # "total-input-tokens" # Total input tokens used in session
        # "total-output-tokens" # Total output tokens used in session
        # "thread-id" # Current thread identifier (omitted until thread starts)
        # "fast-mode" # Whether Fast mode is currently active
        # "raw-output" # Whether raw scrollback mode is active
        # "thread-title" # Current thread title, or thread identifier when unnamed
        # "task-progress" # Latest task progress from update_plan (omitted until available)
      ];
    };

    # MCP servers
    mcp_servers =
      codexMcpServers
      // lib.optionalAttrs (codexMcpServers ? node_repl) {
        node_repl =
          codexMcpServers.node_repl
          // (import ./_node-repl.nix {
            inherit configDir profileDirectory;
            inherit (codexMcpServers.node_repl) command;
            inherit (osConfig.programs.chatgpt.extended.finalPackage) version;
          });
      };
  };

  # Base settings (everything except projects - those are merged at runtime)
  baseSettings = lib.filterAttrsRecursive (_: value: value != null) (
    lib.recursiveUpdate codexDefaultSettings codexSettingsOverrides
  );

  # Nix-managed trusted project directories (static, always-trusted paths)
  nixProjectSettings = {
    projects = {
      "${homeDir}/nixos".trust_level = "trusted";
      "${homeDir}/trees".trust_level = "trusted";
      "/data".trust_level = "trusted";
      "/data/dev/azure".trust_level = "trusted";
      "/data/agents/cloudflare-watch-party".trust_level = "trusted";
      "/data/projects/igit/nixpkgs-review-gha".trust_level = "trusted";
    };
  };
in
{
  inherit
    baseSettings
    nixProjectSettings
    ;
  ruledPaths = lib.filter (lib.hasPrefix "/") (
    lib.attrNames baseSettings.permissions.workspace.filesystem
  );
}
