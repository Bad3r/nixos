# Shared telemetry, analytics, and background update controls for Antigravity CLI and Hub.
let
  # `language_server` telemetry/analytics flag (`agy acp` and Hub `language_server`).
  # External root `agy` builds compile out `--disable_telemetry`.
  languageServerFlags = [ "--disable_telemetry" ];

  # Disable implicit config watch, usage statistics, and npm update checks in
  # `chrome-devtools-mcp` child processes spawned by Antigravity.
  # DISABLE_TELEMETRY stops the modern-web-guidance plugin's CLI from sending
  # its search queries to Google.
  sharedEnv = {
    CHROME_DEVTOOLS_MCP_NO_CONFIG_DISCOVERY = "1";
    CHROME_DEVTOOLS_MCP_NO_USAGE_STATISTICS = "1";
    CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS = "1";
    DISABLE_TELEMETRY = "1";
  };

  cliEnv = sharedEnv // {
    AGY_CLI_DISABLE_AUTO_UPDATE = "true";
  };

  # Hub stores UI settings as strings in app_storage.json; `SettingsService`
  # compares `items.autoCheckForUpdates === "true"`.
  hubStorage = {
    autoCheckForUpdates = "false";
  };

  # Known `agy` subcommands pinned against upstream `--help` output.
  knownSubcommands = [
    "acp"
    "agent"
    "agents"
    "changelog"
    "conversations"
    "help"
    "install"
    "login"
    "logout"
    "mcp"
    "mic-serve"
    "models"
    "plugin"
    "plugins"
    "remote-control"
    "update"
    "usage"
  ];

  # Wrap `agy` with the controlled shell, disabled auto-updates and MCP checks,
  # local template overrides, proxy routing, and `--disable_telemetry` on `acp`
  # (rejecting falsy overrides before `--`).
  wrapAgy =
    {
      lib,
      pkgs,
      package,
      shell,
      scratchDir,
      templatesDir ? null,
      proxy ? null,
    }:
    let
      proxyHelper = import ./_proxy.nix;
      googleDeveloperKnowledge = import ./_google-developer-knowledge.nix;
      exportEnv = lib.concatStringsSep "\n" (
        lib.mapAttrsToList (name: value: "export ${name}=${lib.escapeShellArg value}") cliEnv
      );
      proxyAndTemplatesEnv = proxyHelper.mkWrapperEnvSnippet {
        inherit lib templatesDir proxy;
        isHub = false;
      };
    in
    pkgs.symlinkJoin (
      {
        name = "antigravity-cli-${package.version or "custom"}";
        paths = [ package ];
        postBuild = ''
          rm -f "$out/bin/agy"
          mkdir -p "$out/bin"
          cat > "$out/bin/agy" <<'WRAPPER_EOF'
          #!${pkgs.runtimeShell}
          set -euo pipefail
          export PATH="${shell.antigravityBashWrapper}/bin:${shell.rmShim}/bin''${PATH:+:$PATH}"
          ${exportEnv}
          ${googleDeveloperKnowledge.envSnippet}
          if [ -z "''${TMPDIR:-}" ] && [ -d ${lib.escapeShellArg scratchDir} ] && [ -w ${lib.escapeShellArg scratchDir} ] &&
            mkdir -p ${lib.escapeShellArg (import ../_harness-tmp.nix scratchDir)}; then
            export TMPDIR=${lib.escapeShellArg (import ../_harness-tmp.nix scratchDir)}
          fi
          ${proxyAndTemplatesEnv}
          if [ "''${1:-}" = "acp" ]; then
            shift
            for arg in "$@"; do
              [ "$arg" = "--" ] && break
              case "$arg" in
                -disable_telemetry=* | --disable_telemetry=* | -disable-telemetry=* | --disable-telemetry=*)
                  val="''${arg#*=}"
                  case "$val" in
                    1 | t | T | TRUE | true | True) ;;
                    *)
                      echo "agy: telemetry is disabled by NixOS configuration and cannot be re-enabled ($arg)" >&2
                      exit 2
                      ;;
                  esac
                  ;;
              esac
            done
            set -- acp --disable_telemetry "$@"
          fi
          exec -a "$0" ${lib.escapeShellArg "${package}/bin/agy"} "$@"
          WRAPPER_EOF
          chmod +x "$out/bin/agy"
        '';
      }
      // lib.optionalAttrs (package ? version) { inherit (package) version; }
      // {
        meta = (package.meta or { }) // {
          mainProgram = "agy";
        };
      }
    );
in
{
  inherit
    cliEnv
    hubStorage
    knownSubcommands
    languageServerFlags
    sharedEnv
    wrapAgy
    ;
}
