{
  config,
  lib,
  inputs,
  ...
}:
let
  rawServers = config.flake.lib.agents._internal.mcp.raw;

  validSources = [
    "nix"
    "nixpkgs"
    "http"
    "sse"
    "npx"
    "app"
  ];

  validAuthModes = [ "gh" ];

  registry = import ./_registry.nix { inherit lib; };
  inherit (registry) validClients;
  validateAllowedFields = registry.validateAllowedFields "MCP";

  docClientOrder = [
    "codex"
    "claude"
    "antigravity"
  ];

  clientLabels = {
    antigravity = "Antigravity";
    claude = "Claude Code";
    codex = "Codex";
  };

  validNetworkModes = [
    "limited"
    "full"
  ];

  requiredFields = {
    nix = [ "package" ];
    nixpkgs = [ "package" ];
    http = [ "url" ];
    sse = [ "url" ];
    npx = [ "package" ];
    app = [
      "app"
      "program"
    ];
  };

  optionalFields = {
    nix = [ "secretEnvVar" ];
    nixpkgs = [
      "program"
      "args"
      "timeout"
      "toolTimeout"
      "autoApprove"
      "envVars"
      "auth"
    ];
    http = [ "timeout" ];
    sse = [ "timeout" ];
    npx = [
      "timeout"
      "args"
      "app"
    ];
    app = [
      "args"
      "timeout"
      "toolTimeout"
      "autoApprove"
    ];
  };

  validateNonEmptyString =
    serverName: field: value:
    if builtins.isString value && value != "" then
      value
    else
      throw "Agent MCP server '${serverName}' requires non-empty string field '${field}'";

  validateDocs =
    serverName: docs:
    let
      validatedDocs = validateAllowedFields "'${serverName}'.docs'" [
        "primaryUse"
        "accessNotes"
        "example"
      ] docs;
      requiredDocFields = [
        "primaryUse"
        "accessNotes"
        "example"
      ];
      missingFields = lib.filter (field: !(validatedDocs ? ${field})) requiredDocFields;
    in
    if missingFields != [ ] then
      throw "Agent MCP server '${serverName}' missing docs fields: ${lib.concatStringsSep ", " missingFields}"
    else
      lib.mapAttrs (field: value: validateNonEmptyString serverName "docs.${field}" value) validatedDocs;

  validateStringList =
    serverName: field: values:
    if !builtins.isList values then
      throw "Agent MCP server '${serverName}' requires list field '${field}'"
    else if !lib.all (value: builtins.isString value && value != "") values then
      throw "Agent MCP server '${serverName}' requires all '${field}' entries to be non-empty strings"
    else
      builtins.sort builtins.lessThan (lib.unique values);

  validateOrderedStringList =
    serverName: field: values:
    if !builtins.isList values then
      throw "Agent MCP server '${serverName}' requires list field '${field}'"
    else if !lib.all (value: builtins.isString value && value != "") values then
      throw "Agent MCP server '${serverName}' requires all '${field}' entries to be non-empty strings"
    else
      values;

  validateAuth =
    serverName: auth:
    if lib.elem auth validAuthModes then
      auth
    else
      throw "Agent MCP server '${serverName}' has invalid auth '${toString auth}'. Valid: ${toString validAuthModes}";

  validateNetwork =
    serverName: network:
    let
      validatedNetwork =
        if builtins.isAttrs network then
          validateAllowedFields "'${serverName}'.network'" [
            "mode"
            "allowedDomains"
          ] network
        else
          throw "Agent MCP server '${serverName}' requires attrset field 'network'";
      mode = validatedNetwork.mode or "limited";
      allowedDomains =
        if validatedNetwork ? allowedDomains then
          validateStringList serverName "network.allowedDomains" validatedNetwork.allowedDomains
        else
          [ ];
    in
    if lib.elem mode validNetworkModes then
      {
        inherit mode allowedDomains;
      }
    else
      throw "Agent MCP server '${serverName}' has invalid network.mode '${mode}'. Valid: ${toString validNetworkModes}";

  validateClients =
    serverName: clients:
    let
      normalizedClients = builtins.sort builtins.lessThan clients;
      unknownClients = lib.filter (client: !(lib.elem client validClients)) normalizedClients;
    in
    if !builtins.isList clients then
      throw "Agent MCP server '${serverName}' requires list field 'clients'"
    else if !lib.all builtins.isString normalizedClients then
      throw "Agent MCP server '${serverName}' requires all 'clients' entries to be strings"
    else if unknownClients != [ ] then
      throw ''
        Agent MCP server '${serverName}' has unknown clients: ${lib.concatStringsSep ", " unknownClients}

        Valid clients: ${lib.concatStringsSep ", " validClients}
      ''
    else
      lib.unique normalizedClients;

  validateServer =
    serverName: rawServer:
    let
      source =
        rawServer.source or (throw "Agent MCP server '${serverName}' missing required field 'source'");
      validSource = lib.elem source validSources;
      required = requiredFields.${source} or [ ];
      optional = optionalFields.${source} or [ ];
      allowedFields = [
        "source"
        "clients"
        "docs"
        "network"
      ]
      ++ required
      ++ optional;
      validatedServer = validateAllowedFields "'${serverName}'" allowedFields rawServer;
      missingFields = lib.filter (field: !(validatedServer ? ${field})) (
        [
          "clients"
          "docs"
        ]
        ++ required
      );
    in
    if !validSource then
      throw "Agent MCP server '${serverName}' has invalid source '${source}'. Valid: ${toString validSources}"
    else if missingFields != [ ] then
      throw "Agent MCP server '${serverName}' (${source}) missing required fields: ${toString missingFields}"
    else if
      validatedServer ? app
      && !(
        config.flake.lib.nixos.hasApp validatedServer.app
        || config.flake.lib.nixos.hasBrowser validatedServer.app
      )
    then
      throw "Agent MCP server '${serverName}' names app '${validatedServer.app}', which has no flake.nixosModules.apps or browsers entry"
    else
      validatedServer
      // {
        name = serverName;
        autoApprove = validatedServer.autoApprove or false;
        clients = validateClients serverName validatedServer.clients;
        docs = validateDocs serverName validatedServer.docs;
        network =
          if validatedServer ? network then
            validateNetwork serverName validatedServer.network
          else
            {
              mode = "limited";
              allowedDomains = [ ];
            };
      }
      // lib.optionalAttrs (validatedServer ? args) {
        args = validateOrderedStringList serverName "args" validatedServer.args;
      }
      // lib.optionalAttrs (validatedServer ? envVars) {
        envVars = validateStringList serverName "envVars" validatedServer.envVars;
      }
      // lib.optionalAttrs (validatedServer ? auth) {
        auth = validateAuth serverName validatedServer.auth;
      };

  validatedServers = lib.mapAttrs validateServer rawServers;

  defaultTimeoutSec = 60;

  mkTimeouts = sec: {
    startup_timeout_sec = sec;
    startup_timeout_ms = sec * 1000;
  };

  # Claude Code reads `timeout`, Codex `tool_timeout_sec`.
  mkToolTimeouts = sec: {
    tool_timeout_sec = sec;
    timeout = sec * 1000;
  };

  # An app's server exists only where the host turns the app's row on.
  enabledOn =
    osConfig: server:
    !(server ? app) || lib.attrByPath [ "programs" server.app "extended" "enable" ] false osConfig;

  mkServerConfig =
    {
      pkgs,
      mcpPkgs,
      osConfig,
    }:
    name:
    let
      meta =
        validatedServers.${name}
          or (throw "Unknown MCP server: ${name}. Valid: ${toString (lib.attrNames validatedServers)}");

      timeouts = mkTimeouts (meta.timeout or defaultTimeoutSec);

      handlers = {
        nix =
          let
            pkg = mcpPkgs.${meta.package};
            binPath = "${pkg}/bin/${meta.package}";
          in
          if meta ? secretEnvVar then
            let
              wrapper = pkgs.writeShellApplication {
                name = "${name}-wrapper";
                runtimeInputs = [
                  pkgs.coreutils
                  pkg
                ];
                text = /* bash */ ''
                  secret_path="''${XDG_DATA_HOME:-$HOME/.local/share}/context7/api-key"
                  if [ -r "$secret_path" ] && [ -s "$secret_path" ]; then
                    # Context7 supports unauthenticated access; export auth only when the optional secret exists.
                    if ! secret_value="$(tr -d '\r\n' < "$secret_path")"; then
                      echo "Failed to read Context7 secret from $secret_path" >&2
                      exit 1
                    fi
                    export ${meta.secretEnvVar}="$secret_value"
                  fi
                  exec ${binPath} "$@"
                '';
              };
            in
            {
              command = "${wrapper}/bin/${name}-wrapper";
              args = [ ];
              type = "stdio";
            }
            // timeouts
          else
            {
              command = binPath;
              args = [ ];
              type = "stdio";
            }
            // timeouts;

        nixpkgs =
          let
            pkg = pkgs.${meta.package};
            binPath = if meta ? program then lib.getExe' pkg meta.program else lib.getExe pkg;
            toolTimeouts = lib.optionalAttrs (meta ? toolTimeout) (mkToolTimeouts meta.toolTimeout);
          in
          if (meta.auth or null) == "gh" then
            let
              wrapper = pkgs.writeShellApplication {
                name = "${name}-mcp-wrapper";
                runtimeInputs = [
                  pkgs.gh
                  pkg
                ];
                text = /* bash */ ''
                  if [ -z "''${GITHUB_PERSONAL_ACCESS_TOKEN:-}" ]; then
                    if ! token="$(gh auth token)"; then
                      echo "${name} MCP: failed to read token from 'gh auth token' (run 'gh auth login')" >&2
                      exit 1
                    fi
                    if [ -z "$token" ]; then
                      echo "${name} MCP: 'gh auth token' returned an empty token (run 'gh auth login')" >&2
                      exit 1
                    fi
                    export GITHUB_PERSONAL_ACCESS_TOKEN="$token"
                  fi
                  exec ${binPath} "$@"
                '';
              };
            in
            {
              command = lib.getExe wrapper;
              args = meta.args or [ ];
              type = "stdio";
            }
            // timeouts
            // toolTimeouts
          else
            {
              command = binPath;
              args = meta.args or [ ];
              type = "stdio";
            }
            // timeouts
            // toolTimeouts;

        http = {
          inherit (meta) url;
          type = "http";
        }
        // timeouts;

        # `toolTimeout` may read the app's settings.
        app =
          let
            cfg = osConfig.programs.${meta.app}.extended;
            toolTimeout = if lib.isFunction meta.toolTimeout then meta.toolTimeout cfg else meta.toolTimeout;
          in
          {
            command =
              if lib.isFunction meta.program then
                meta.program cfg
              else
                lib.getExe' (cfg.finalPackage or cfg.package) meta.program;
            args = meta.args or [ ];
            type = "stdio";
          }
          // timeouts
          // lib.optionalAttrs (meta ? toolTimeout) (mkToolTimeouts toolTimeout);

        sse = {
          command = "${lib.getExe' pkgs.nodejs "npx"}";
          args = [
            "mcp-remote"
            meta.url
          ];
          type = "stdio";
        }
        // timeouts;

        npx =
          if name == "playwright" then
            let
              wrapper = pkgs.writeShellScriptBin "playwright-mcp-wrapper" ''
                set -euo pipefail

                browser_executable=""
                browser_flag=""

                for candidate in google-chrome-stable google-chrome chromium chromium-browser; do
                  if command -v "$candidate" >/dev/null 2>&1; then
                    browser_executable="$(command -v "$candidate")"
                    if [ "$candidate" = "google-chrome-stable" ] || [ "$candidate" = "google-chrome" ]; then
                      browser_flag="--browser=chrome"
                    fi
                    break
                  fi
                done

                if [ -z "$browser_executable" ]; then
                  echo "playwright MCP: no supported browser in PATH (google-chrome-stable, google-chrome, chromium, chromium-browser)." >&2
                  echo "playwright MCP: install one of those browsers to avoid browser_install downloads." >&2
                  exit 1
                fi

                exec ${lib.getExe' pkgs.nodejs "npx"} \
                  -y \
                  ${meta.package} \
                  "--executable-path=$browser_executable" \
                  ''${browser_flag:+$browser_flag} \
                  "$@"
              '';
            in
            {
              command = "${wrapper}/bin/playwright-mcp-wrapper";
              args = meta.args or [ ];
              type = "stdio";
            }
            // timeouts
          else if name == "chrome-devtools" then
            let
              wrapper = pkgs.writeShellScriptBin "chrome-devtools-mcp-wrapper" ''
                set -euo pipefail

                export CHROME_DEVTOOLS_MCP_NO_USAGE_STATISTICS=1
                export CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS=1
                export NPM_CONFIG_UPDATE_NOTIFIER=false

                for arg in "$@"; do
                  if [ "$arg" = "--" ]; then
                    echo "chrome-devtools MCP: standalone -- would disable mandatory privacy options." >&2
                    exit 2
                  fi
                done

                browser_executable=""

                for candidate in google-chrome-stable google-chrome chromium chromium-browser; do
                  if command -v "$candidate" >/dev/null 2>&1; then
                    browser_executable="$(command -v "$candidate")"
                    break
                  fi
                done

                if [ -z "$browser_executable" ]; then
                  echo "chrome-devtools MCP: no supported browser in PATH (google-chrome-stable, google-chrome, chromium, chromium-browser)." >&2
                  echo "chrome-devtools MCP: install one of those browsers or use --browserUrl/--wsEndpoint to attach to an existing debug session." >&2
                  exit 1
                fi

                exec ${lib.getExe' pkgs.nodejs "npx"} \
                  -y \
                  ${meta.package} \
                  "--executablePath=$browser_executable" \
                  "$@" \
                  --no-usage-statistics \
                  --no-performance-crux
              '';
            in
            {
              command = "${wrapper}/bin/chrome-devtools-mcp-wrapper";
              args = meta.args or [ ];
              type = "stdio";
            }
            // timeouts
          else if name == "firefox" then
            let
              cfg = osConfig.programs.${meta.app}.extended;
              browser = lib.getExe (cfg.finalPackage or cfg.package);
              geckodriver = osConfig.programs.geckodriver.extended;
              driver =
                if geckodriver.enable then
                  geckodriver.finalPackage or geckodriver.package
                else
                  throw "Agent MCP server '${name}' needs the geckodriver app row on";
              wrapper = pkgs.writeShellScriptBin "firefox-mcp-wrapper" ''
                set -euo pipefail

                # The privileged, prefs, and bidi modules need this in Firefox's own environment.
                export MOZ_REMOTE_ALLOW_SYSTEM_ACCESS=1
                export MOZ_CRASHREPORTER_DISABLE=1
                export SE_AVOID_STATS=true
                export DO_NOT_TRACK=1
                export NPM_CONFIG_UPDATE_NOTIFIER=false

                # The server searches PATH for geckodriver before it downloads a binary.
                export PATH=${lib.makeBinPath [ driver ]}:"$PATH"

                exec ${lib.getExe' pkgs.nodejs "npx"} \
                  -y \
                  ${meta.package} \
                  "--firefox-path=${browser}" \
                  "$@"
              '';
            in
            {
              command = "${wrapper}/bin/firefox-mcp-wrapper";
              args = meta.args or [ ];
              type = "stdio";
            }
            // timeouts
          else
            {
              command = "${lib.getExe' pkgs.nodejs "npx"}";
              args = [
                "-y"
                meta.package
              ]
              ++ (meta.args or [ ]);
              type = "stdio";
            }
            // timeouts;
      };
    in
    handlers.${meta.source}
      or (throw "Unknown MCP source type: ${meta.source}. Valid: ${toString (lib.attrNames handlers)}");

  mkServer =
    { pkgs, osConfig }:
    name:
    let
      mcpPkgs = inputs.mcp-servers-nix.packages.${pkgs.stdenv.hostPlatform.system};
    in
    mkServerConfig { inherit pkgs mcpPkgs osConfig; } name;

  mkServers =
    args: enabled:
    let
      inherit (lib.partition (name: validatedServers ? ${name}) enabled) right wrong;
      catalogNames = lib.concatStringsSep ", " (lib.attrNames validatedServers);
      result = lib.genAttrs right (mkServer args);
    in
    if wrong != [ ] then
      lib.warn "Unknown MCP server(s): ${lib.concatStringsSep ", " wrong}. Valid: ${catalogNames}" result
    else
      result;

  mkClientServers =
    client: args: enabled:
    let
      servers = mkServers args enabled;
    in
    # Codex infers transport from command/url and uses seconds for timeouts.
    if client == "codex" then
      lib.mapAttrs (
        name: server:
        builtins.removeAttrs server [
          "type"
          "startup_timeout_ms"
          "timeout"
        ]
        // lib.optionalAttrs validatedServers.${name}.autoApprove {
          default_tools_approval_mode = "approve";
        }
        // lib.optionalAttrs (validatedServers.${name} ? envVars) {
          env_vars = validatedServers.${name}.envVars;
        }
      ) servers
    else if client == "antigravity" then
      # Antigravity uses serverUrl for Streamable HTTP, drops type/per-ms keys,
      # and uses one timeoutSeconds field (default 300s connect / 180s call).
      lib.mapAttrs (
        _name: server:
        let
          effectiveTimeoutSec = lib.max (server.startup_timeout_sec or 0) (server.tool_timeout_sec or 0);
          timeoutAttr = lib.optionalAttrs (effectiveTimeoutSec > 180) {
            timeoutSeconds = effectiveTimeoutSec;
          };
        in
        if server ? url then
          { serverUrl = server.url; } // timeoutAttr
        else
          builtins.removeAttrs server [
            "type"
            "startup_timeout_sec"
            "startup_timeout_ms"
            "tool_timeout_sec"
            "timeout"
          ]
          // timeoutAttr
      ) servers
    else
      servers;

  clientServerNames =
    client:
    lib.filter (name: lib.elem client validatedServers.${name}.clients) (
      builtins.sort builtins.lessThan (lib.attrNames validatedServers)
    );

  compiledClients = lib.genAttrs validClients (
    client:
    let
      names = clientServerNames client;
      enabledNames = osConfig: lib.filter (name: enabledOn osConfig validatedServers.${name}) names;
    in
    {
      inherit names enabledNames;
      servers =
        { pkgs, osConfig }: mkClientServers client { inherit pkgs osConfig; } (enabledNames osConfig);
      # Claude Code approves MCP tools through permission rules, not server entries.
      autoApproved =
        osConfig: lib.filter (name: validatedServers.${name}.autoApprove) (enabledNames osConfig);
    }
  );

  renderClientList =
    clients:
    let
      orderedClients = lib.filter (client: lib.elem client clients) docClientOrder;
    in
    if orderedClients == [ ] then
      "None"
    else
      lib.concatStringsSep ", " (map (client: clientLabels.${client}) orderedClients);

  escapeTableCell = value: lib.replaceStrings [ "|" "\n" ] [ "\\|" " " ] value;

  padRight =
    width: value:
    let
      padding = width - lib.stringLength value;
    in
    value + lib.concatStrings (builtins.genList (_: " ") (if padding > 0 then padding else 0));

  tableHeaders = [
    "Tool"
    "Default Clients"
    "Primary Use"
    "Access Notes"
    "Example"
  ];

  renderReferenceMarkdown =
    let
      serverNames = builtins.sort builtins.lessThan (lib.attrNames validatedServers);
      rows = map (
        name:
        let
          server = validatedServers.${name};
        in
        [
          "`${escapeTableCell server.name}`"
          (escapeTableCell (renderClientList server.clients))
          (escapeTableCell server.docs.primaryUse)
          (escapeTableCell server.docs.accessNotes)
          (escapeTableCell server.docs.example)
        ]
      ) serverNames;
      allRows = [ tableHeaders ] ++ rows;
      columnCount = builtins.length tableHeaders;
      columnWidths = builtins.genList (
        index: lib.foldl' lib.max 0 (map (row: lib.stringLength (builtins.elemAt row index)) allRows)
      ) columnCount;
      renderTableRow =
        cells:
        let
          paddedCells = builtins.genList (
            index: padRight (builtins.elemAt columnWidths index) (builtins.elemAt cells index)
          ) columnCount;
        in
        "| " + lib.concatStringsSep " | " paddedCells + " |";
      renderRule =
        "| "
        + lib.concatStringsSep " | " (
          map (width: lib.concatStrings (builtins.genList (_: "-") width)) columnWidths
        )
        + " |";
      renderedRows = map renderTableRow rows;
    in
    lib.concatStringsSep "\n" (
      [
        "# MCP Tools"
        ""
        "Generated from `flake.lib.agents.mcp.servers`. `Default Clients` shows which Nix-managed clients enable each server out of the box. Use `/mcp` to inspect current runtime availability."
        ""
        (renderTableRow tableHeaders)
        renderRule
      ]
      ++ renderedRows
      ++ [ "" ]
    );
in
{
  options.flake.lib.agents = {
    _internal.mcp.raw = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
      description = "Canonical raw MCP server specifications compiled into public agent outputs.";
    };

    mcp = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
      description = "Compiled MCP registries, client profiles, docs, and runtime builders.";
    };
  };

  config.flake.lib.agents.mcp = {
    servers = validatedServers;
    clients = compiledClients;
    docs.referenceMarkdown = renderReferenceMarkdown;
    inherit
      defaultTimeoutSec
      mkServer
      mkServers
      ;
  };
}
