/*
  Home Manager activation for Antigravity CLI and Antigravity Hub.

  antigravity-apply-config atomically merges Nix-declared entries into
  ~/.gemini/config/{mcp_config,hooks,config}.json,
  ~/.gemini/antigravity-cli/settings.json (when CLI is enabled), and
  ${XDG_CONFIG_HOME:-$HOME/.config}/Antigravity/app_storage.json (when Hub is
  enabled) while leaving runtime state (installedFrom plugin provenance,
  sidecars, trustedWorkspaces, Hub orchestrator model IDs, and UI storage)
  intact. With the Hub enabled, Stylix owns the theme mode and seeds. The record
  lives in ~/.gemini/config/.nix-managed.json so entries dropped from Nix are
  removed on the next switch.

  Also removes a manual `herdr integration install` block without clobbering
  unrelated entries.

  antigravity-agentapi-shims points each existing app data directory's
  bin/agentapi at an installed binary. The CLI and the Hub write that shim from
  os.Executable() whenever an agent runs a command and put its directory first
  on the command's PATH, so after an upgrade it keeps naming the previous store
  path until the next command. The Hub's IDE install wizard copies the Hub's
  data directory, shim included, into ~/.gemini/antigravity-ide.
*/
{
  lib,
  pkgs,
  mcpServersFile,
  hooksFile,
  pluginsFile,
  userSettingsFile,
  stateFile,
  cliSettingsFile ? null,
  hubStorageFile ? null,
  xdgConfigHome ? null,
  cliEnabled ? false,
  agyPkg ? null,
  marketplacePlugins ? [ ],
  agentapiShims ? [ ],
}:
let
  agentapiShimsScript = pkgs.writeShellApplication {
    name = "antigravity-agentapi-shims";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.diffutils
    ];
    text = builtins.readFile ./_agentapi-shims.sh;
  };

  applyConfig = pkgs.writeShellApplication {
    name = "antigravity-apply-config";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.diffutils
      pkgs.jq
    ];
    excludeShellChecks = [ "SC2016" ];
    text = builtins.readFile ./_apply-config.sh;
  };

  installPluginsEnabled = cliEnabled && agyPkg != null && marketplacePlugins != [ ];
  agyBin = lib.getExe agyPkg;
  cliArg = if cliSettingsFile != null then "${cliSettingsFile}" else "";
  hubArg = if hubStorageFile != null then "${hubStorageFile}" else "";
  xdgConfigArg = if xdgConfigHome != null then xdgConfigHome else "";
in
{
  inherit applyConfig agentapiShimsScript;

  activation =
    lib.optionalAttrs installPluginsEnabled {
      installAntigravityPlugins = lib.hm.dag.entryAfter [ "writeBoundary" ] (
        ''
          export PATH="${
            lib.makeBinPath [
              pkgs.git
              pkgs.jq
            ]
          }:$PATH"
          run ${lib.getExe applyConfig} --check "" "" "" "" "" ${lib.escapeShellArg cliArg} ${lib.escapeShellArg hubArg} ${lib.escapeShellArg xdgConfigArg}

          curl=${pkgs.curl}/bin/curl
          agy=${lib.escapeShellArg agyBin}
          marketplace_plugins=(
            ${lib.concatMapStringsSep "\n" (
              p:
              lib.escapeShellArgs [
                p.name
                p.marketplace
                p.ref
              ]
            ) marketplacePlugins}
          )

        ''
        + builtins.readFile ./_install-plugins.sh
      );
    }
    // lib.optionalAttrs (agentapiShims != [ ]) {
      antigravityAgentapiShims = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${lib.getExe agentapiShimsScript} ${
          lib.concatMapStringsSep " " (
            s: ''"$HOME"/${lib.escapeShellArg s.appDir} ${lib.escapeShellArg s.target}''
          ) agentapiShims
        }
      '';
    }
    // {
      antigravitySetup =
        lib.hm.dag.entryAfter
          ([ "writeBoundary" ] ++ lib.optional installPluginsEnabled "installAntigravityPlugins")
          ''
            run ${lib.getExe applyConfig} \
              ${mcpServersFile} \
              ${hooksFile} \
              ${pluginsFile} \
              ${userSettingsFile} \
              ${stateFile} \
              ${lib.escapeShellArg cliArg} \
              ${lib.escapeShellArg hubArg} \
              ${lib.escapeShellArg xdgConfigArg}
          '';
    };
}
