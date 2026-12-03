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
    * The menu entry and a bare `sunshine` start sunshine.service; options such as `--creds` reach the server binary.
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
      trayIcon =
        {
          file,
          slot,
          fullOpacity ? false,
        }:
        config.lib.stylix.colors {
          template = builtins.replaceStrings ([ "base04-hex" ] ++ lib.optional fullOpacity ''opacity=".7"'') (
            [ "${slot}-hex" ] ++ lib.optional fullOpacity ""
          ) (builtins.readFile ../stylix/icons/${file}.svg.mustache);
          extension = ".svg";
        };
      configuredPackage = cfg.package.overrideAttrs (old: {
        # Tracks each client's last stream and unpairs clients idle past client_idle_timeout.
        patches = (old.patches or [ ]) ++ [ ./sunshine-client-last-seen.patch ];
        postInstall = (old.postInstall or "") + ''
          imagesDir="$out/assets/web/images"
          for icon in logo-sunshine.svg sunshine-playing.svg sunshine-pausing.svg sunshine-locked.svg; do
            if [ ! -f "$imagesDir/$icon" ]; then
              echo "Expected Sunshine tray icon $imagesDir/$icon not found" >&2
              exit 1
            fi
          done
          install -m 444 ${
            trayIcon {
              file = "sunshine-tray";
              slot = "base04";
            }
          } "$imagesDir/logo-sunshine.svg"
          install -m 444 ${
            trayIcon {
              file = "sunshine-tray";
              slot = "base09";
              fullOpacity = true;
            }
          } "$imagesDir/sunshine-playing.svg"
          install -m 444 ${
            trayIcon {
              file = "sunshine-tray-pausing";
              slot = "base04";
            }
          } "$imagesDir/sunshine-pausing.svg"
          install -m 444 ${
            trayIcon {
              file = "sunshine-tray-locked";
              slot = "base04";
            }
          } "$imagesDir/sunshine-locked.svg"
        '';
      });
      # A distinct wrapper name keeps /run/wrappers from shadowing the PATH front-end below.
      serverWrapper = "sunshine-server";
      sunshineBin =
        if cfg.capSysAdmin then
          "${config.security.wrapperDir}/${serverWrapper}"
        else
          lib.getExe configuredPackage;
      # The menu entry and the `sunshine` command start the unit, because a bare
      # instance runs without the Nix settings and the Mesh CSRF origin.
      frontendPackage = pkgs.symlinkJoin {
        name = "sunshine-frontend-${configuredPackage.version}";
        paths = [ configuredPackage ];
        meta = configuredPackage.meta // {
          mainProgram = "sunshine";
        };
        postBuild = ''
          rm "$out/bin/sunshine"
          cat > "$out/bin/sunshine" <<'EOF'
          #!${pkgs.runtimeShell}
          if [ "$#" -eq 0 ]; then
            exec ${pkgs.systemd}/bin/systemctl --user start sunshine.service
          fi
          case "$1" in
            -*) exec ${lib.escapeShellArg (lib.getExe configuredPackage)} "$@" ;;
          esac
          echo "sunshine: settings come from services.sunshine.extended; run 'sunshine' without arguments to start sunshine.service" >&2
          exit 2
          EOF
          chmod 555 "$out/bin/sunshine"
        '';
      };
      configFile = (pkgs.formats.keyValue { }).generate "sunshine.conf" config.services.sunshine.settings;
      idleCfg = cfg.idleUnpair;
      # Derive the Mesh CSRF origin from the live interface address so the secret
      # Mesh IP stays out of the Nix store while direct Mesh Web UI requests pass CSRF.
      sunshineLauncher = pkgs.writeShellScript "sunshine-launcher" ''
        # Expose /run/opengl-driver/lib (e.g. libnvidia-encode.so.1 for NVENC) to the user service.
        if [ -d /run/opengl-driver/lib ]; then
          export LD_LIBRARY_PATH="/run/opengl-driver/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
        fi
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

        idleUnpair = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "Whether Sunshine unpairs clients that go without a stream longer than their timeout, checked as they connect and once a minute.";
          };

          guestTimeout = lib.mkOption {
            type = lib.types.ints.between 120 2147483647;
            default = 600;
            description = "Seconds without pairing, a launch, a resume, or a stream before a client outside trustedClientsFile is unpaired.";
          };

          trustedTimeout = lib.mkOption {
            type = lib.types.ints.between 120 2147483647;
            default = 30 * 24 * 60 * 60;
            description = "Seconds without pairing, a launch, a resume, or a stream before a client in trustedClientsFile is unpaired.";
          };

          trustedClientsFile = lib.mkOption {
            type = lib.types.nullOr (lib.types.strMatching "/.+");
            default = null;
            description = "File of trusted client certificate SHA-256 fingerprints, one per line, as `cert_sha256` in /api/clients/list or the line `openssl x509 -fingerprint -sha256` prints; `#` starts a comment. Sunshine unpairs nobody while this file is unreadable or malformed.";
          };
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

        finalPackage = lib.mkOption {
          type = lib.types.package;
          readOnly = true;
          description = "Resolved Sunshine package with Stylix-themed tray icons applied.";
        };
      };

      config = lib.mkIf cfg.enable {
        services.sunshine.extended.finalPackage = configuredPackage;

        services.sunshine = {
          enable = true;
          inherit (cfg) autoStart;
          package = frontendPackage;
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
            (lib.mkIf idleCfg.enable (
              {
                client_idle_timeout = idleCfg.guestTimeout;
                trusted_client_idle_timeout = idleCfg.trustedTimeout;
              }
              // lib.optionalAttrs (idleCfg.trustedClientsFile != null) {
                trusted_clients_file = idleCfg.trustedClientsFile;
              }
            ))
            cfg.settings
          ];
        };

        security.wrappers.${serverWrapper} = lib.mkIf cfg.capSysAdmin {
          owner = "root";
          group = "root";
          capabilities = "cap_sys_admin+p";
          source = lib.getExe configuredPackage;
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
