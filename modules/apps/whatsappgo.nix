/*
  Package: whatsappgo
  Description: Native WhatsApp client for Linux.
  Homepage: https://github.com/shukiv/whatsappgo
  Documentation: https://github.com/shukiv/whatsappgo#readme
  Repository: https://github.com/shukiv/whatsappgo

  Summary:
    * Runs one linked device under a dedicated system account.
    * Applies separate Landrun policies to the daemon, desktop and CLI.
    * Runs the desktop on Wayland, or on X11 without isolation from other X11 clients.
    * Disables previews, bug reports, runtime updates, profile export and MCP.

  Usage:
    * Authenticate with sudo on each launch. WhatsAppGo prompts graphically and whatsappctl prompts in the terminal.
    * Exchange attachments through /var/lib/whatsappgo-transfer after logging in again.
    * The daemon starts at boot. Only the open desktop forwards notifications.
    * The isolated profile starts empty. Existing profiles under the owner's home stay untouched.
*/
{ config, ... }:
let
  inherit (config.flake.lib) octicons;

  WhatsAppGoOverlay =
    { config, lib, ... }:
    let
      cfg = config.programs.whatsappgo.extended;
      renderOcticon =
        slot:
        config.lib.stylix.colors {
          template = octicons.template "chat" 24 slot;
          extension = ".svg";
        };
    in
    {
      config = lib.mkIf cfg.enable {
        nixpkgs.overlays = [
          (final: _prev: {
            whatsappgo = final.callPackage ../../packages/whatsappgo {
              themedIcon = renderOcticon "base05";
              themedTrayIcon = renderOcticon "base04";
            };
          })
        ];
      };
    };

  WhatsAppGoModule =
    {
      config,
      lib,
      pkgs,
      metaOwner,
      ...
    }:
    let
      cfg = config.programs.whatsappgo.extended;
      sandbox = import ./_whatsappgo-launchers.nix {
        inherit
          config
          lib
          pkgs
          metaOwner
          ;
      };
    in
    {
      options.programs.whatsappgo.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable whatsappgo.";
        };

        package = lib.mkPackageOption pkgs "whatsappgo" { };
      };

      config = lib.mkIf cfg.enable {
        programs.landrun.extended.enable = lib.mkOverride 1050 true;
        environment.systemPackages = [ sandbox.clients ];

        users = {
          groups = {
            whatsappgo = { };
            whatsappgo-transfer.members = [
              metaOwner.username
              "whatsappgo"
            ];
          };
          users.whatsappgo = {
            isSystemUser = true;
            group = "whatsappgo";
            home = "/var/lib/whatsappgo";
          };
        };

        systemd = {
          tmpfiles.rules = [
            "d /var/lib/whatsappgo-ui 0700 whatsappgo whatsappgo -"
            "d /var/cache/whatsappgo-ui 0700 whatsappgo whatsappgo -"
            "d /run/whatsappgo-ui 0700 whatsappgo whatsappgo -"
            "d /var/lib/whatsappgo-transfer 0770 root whatsappgo-transfer -"
            "L /var/lib/whatsappgo-ui/Downloads - - - - /var/lib/whatsappgo-transfer"
          ];

          services = {
            whatsappgo-transfer = {
              description = "ID-mapped transfer mount for WhatsAppGo";
              after = [
                "local-fs.target"
                "systemd-tmpfiles-setup.service"
              ];
              before = [ "whatsappgo.service" ];
              unitConfig.RequiresMountsFor = [ "/var/lib/whatsappgo-transfer" ];
              serviceConfig = {
                Type = "oneshot";
                RemainAfterExit = true;
                ExecStart = sandbox.mountTransfer;
                ExecStop = sandbox.unmountTransfer;
              };
            };

            whatsappgo = {
              description = "WhatsAppGo linked device";
              bindsTo = [ "whatsappgo-transfer.service" ];
              after = [
                "network.target"
                "whatsappgo-transfer.service"
              ];
              wantedBy = [ "multi-user.target" ];
              # Wait for the listening socket before starting clients.
              postStart = ''
                until test -S /run/whatsappgo/whatsappd.sock; do
                  sleep 0.1
                done
              '';
              serviceConfig = {
                ExecStart = sandbox.daemon;
                User = "whatsappgo";
                Group = "whatsappgo";
                StateDirectory = "whatsappgo";
                CacheDirectory = "whatsappgo";
                RuntimeDirectory = "whatsappgo";
                StateDirectoryMode = "0700";
                CacheDirectoryMode = "0700";
                RuntimeDirectoryMode = "0700";
                RuntimeDirectoryPreserve = "yes";
                TimeoutStartSec = 20;
                UMask = "0077";
                Restart = "on-failure";
                NoNewPrivileges = true;
                PrivateDevices = true;
                PrivateTmp = true;
                ProtectHome = true;
                ProtectSystem = "strict";
                ProtectKernelTunables = true;
                ProtectKernelModules = true;
                ProtectControlGroups = true;
                RestrictSUIDSGID = true;
                RestrictNamespaces = true;
                RestrictAddressFamilies = [
                  "AF_UNIX"
                  "AF_INET"
                  "AF_INET6"
                ];
                CapabilityBoundingSet = "";
                LimitCORE = 0;
                BindPaths = [ "${sandbox.transferMount}:/var/lib/whatsappgo-transfer" ];
                ExtensionDirectories = lib.optional (sandbox.resolvConfext != null) sandbox.resolvConfext;
              };
            };
          };
        };
      };
    };
in
{
  perSystem = { pkgs, ... }: {
    packages.whatsappgo = pkgs.callPackage ../../packages/whatsappgo { };
  };

  flake.customOverlays.whatsappgo = WhatsAppGoOverlay;
  flake.nixosModules.apps.whatsappgo = WhatsAppGoModule;
}
