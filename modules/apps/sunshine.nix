/*
  Package: sunshine
  Description: Self-hosted low-latency desktop and game stream host for Moonlight clients.
  Homepage: https://app.lizardbyte.dev/Sunshine/
  Documentation: https://docs.lizardbyte.dev/projects/sunshine/latest/
  Repository: https://github.com/LizardByte/Sunshine

  Summary:
    * Streams the active X11 desktop and audio with hardware-accelerated video encoding to Moonlight clients.
    * Supports H.265 (HEVC), AV1, and H.264 streams with mandatory stream encryption.

  Notes:
    * Opens the Web UI (port + 1, default 47990) on the Cloudflare Mesh interface with LAN-origin access.
    * Opens Moonlight client TCP/UDP ports on the local network CIDRs and the Cloudflare Mesh interface.
*/
{ config, ... }:
let
  localNetworkCidrs = config.flake.lib.nixos._firewallLocalNetworkCidrs;
  meshInterface = config.flake.lib.nixos._firewallMeshInterface;

  SunshineModule =
    {
      config,
      lib,
      pkgs,
      hostName,
      ...
    }:
    let
      cfg = config.services.sunshine.extended;
      webUiPort = cfg.port + 1;
      # Port offsets follow nixpkgs' services.sunshine module, excluding port + 1 (Web UI).
      clientTcpPorts = [
        (cfg.port - 5)
        cfg.port
        (cfg.port + 21)
      ];
      clientUdpPorts = [
        (cfg.port + 9)
        (cfg.port + 10)
        (cfg.port + 11)
        (cfg.port + 13)
        (cfg.port + 21)
      ];
      sunshineBin =
        if cfg.capSysAdmin then "${config.security.wrapperDir}/sunshine" else lib.getExe cfg.package;
      configFile = (pkgs.formats.keyValue { }).generate "sunshine.conf" config.services.sunshine.settings;
      # Derive the Mesh CSRF origin from the live interface address so the secret
      # Mesh IP stays out of the Nix store while direct Mesh Web UI requests pass CSRF.
      sunshineLauncher = pkgs.writeShellScript "sunshine-launcher" ''
        mesh_ip=$(${pkgs.iproute2}/bin/ip -4 -o addr show dev ${lib.escapeShellArg meshInterface} 2>/dev/null \
          | ${pkgs.gawk}/bin/awk '{ split($4, a, "/"); print a[1]; exit }')
        origins=${lib.escapeShellArg (config.services.sunshine.settings.csrf_allowed_origins or "")}
        if [ -n "$mesh_ip" ]; then
          mesh_origin="https://$mesh_ip:${toString webUiPort}"
          if [ -n "$origins" ]; then
            origins="$origins,$mesh_origin"
          else
            origins="$mesh_origin"
          fi
        fi
        if [ -n "$origins" ]; then
          exec ${lib.escapeShellArg sunshineBin} ${lib.escapeShellArg "${configFile}"} "csrf_allowed_origins=$origins"
        else
          exec ${lib.escapeShellArg sunshineBin} ${lib.escapeShellArg "${configFile}"}
        fi
      '';
    in
    {
      options.services.sunshine.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable Sunshine.";
        };

        package = lib.mkPackageOption pkgs "sunshine" { };

        port = lib.mkOption {
          type = lib.types.port;
          default = 47989;
          description = "Base port for Sunshine; pairing, control, RTSP, and media ports are offsets from it.";
        };

        autoStart = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether to start Sunshine automatically with graphical-session.target.";
        };

        capSysAdmin = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to grant CAP_SYS_ADMIN to Sunshine for DRM/KMS screen capture.";
        };

        intelEncodeDevice = lib.mkOption {
          type = lib.types.nullOr (lib.types.strMatching "/dev/dri/.+");
          default = null;
          example = "/dev/dri/by-path/pci-0000:00:02.0-render";
          description = "Render node of an Intel GPU that encodes Sunshine streams through VA-API and intel-media-driver, whatever LIBVA_DRIVER_NAME the session sets.";
        };

        settings = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.oneOf [
              lib.types.str
              lib.types.int
              lib.types.bool
            ]
          );
          default = { };
          description = "Extra key-value settings merged into services.sunshine.settings.";
        };

        clientTcpPorts = lib.mkOption {
          type = lib.types.listOf lib.types.port;
          readOnly = true;
          default = clientTcpPorts;
          description = "TCP ports Moonlight clients connect to (excludes the Web UI port).";
        };

        clientUdpPorts = lib.mkOption {
          type = lib.types.listOf lib.types.port;
          readOnly = true;
          default = clientUdpPorts;
          description = "UDP ports Moonlight clients stream video, control, audio, mic, and RTSP over.";
        };
      };

      config = lib.mkIf cfg.enable {
        services.sunshine = {
          enable = true;
          inherit (cfg) package autoStart capSysAdmin;
          # Never open ports globally across Wi-Fi; the Web UI is exposed only on the Mesh interface.
          openFirewall = false;
          settings = lib.mkMerge [
            {
              port = lib.mkDefault cfg.port;
              sunshine_name = lib.mkDefault hostName;
              address_family = lib.mkDefault "ipv4";
              upnp = lib.mkDefault "off";
              origin_web_ui_allowed = lib.mkDefault "lan";
              csrf_allowed_origins = lib.mkDefault "https://${hostName}:${toString webUiPort}";
              lan_encryption_mode = lib.mkDefault 2;
              wan_encryption_mode = lib.mkDefault 2;
              # Avoid IPv4 fragmentation across CloudflareWARP (MTU 1300) and vn-desktop (MTU 1240).
              packetsize = lib.mkDefault 1024;
            }
            (lib.mkIf (cfg.intelEncodeDevice != null) {
              capture = lib.mkDefault "x11";
              encoder = lib.mkDefault "vaapi";
              adapter_name = lib.mkDefault cfg.intelEncodeDevice;
            })
            cfg.settings
          ];
        };

        systemd.user.services.sunshine = {
          after = [ "pipewire-pulse.service" ];
          wants = [ "pipewire-pulse.service" ];
          environment = lib.optionalAttrs (cfg.intelEncodeDevice != null) {
            LIBVA_DRIVER_NAME = "iHD";
            LIBVA_DRIVERS_PATH = "${pkgs.intel-media-driver}/lib/dri";
          };
          serviceConfig.ExecStart = lib.mkForce "${sunshineLauncher}";
        };

        networking.firewall = {
          interfaces.${meshInterface} = {
            allowedTCPPorts = cfg.clientTcpPorts ++ [ webUiPort ];
            allowedUDPPorts = cfg.clientUdpPorts;
          };
          extraInputRules = ''
            ip saddr { ${lib.concatStringsSep ", " localNetworkCidrs} } tcp dport { ${
              lib.concatMapStringsSep ", " toString cfg.clientTcpPorts
            } } accept
            ip saddr { ${lib.concatStringsSep ", " localNetworkCidrs} } udp dport { ${
              lib.concatMapStringsSep ", " toString cfg.clientUdpPorts
            } } accept
          '';
        };
      };
    };
in
{
  flake.nixosModules.apps.sunshine = SunshineModule;
}
