/*
  Package: xrdp
  Description: Open-source Remote Desktop Protocol (RDP) server, bridged here to the live X11 console over Cloudflare Mesh.
  Homepage: https://www.xrdp.org/
  Documentation: https://github.com/neutrinolabs/xrdp/wiki
  Repository: https://github.com/neutrinolabs/xrdp

  Summary:
    * Listens for RDP connections on TCP 3389 with TLS 1.2/1.3 and Linux PAM authentication.
    * Bridges each session to the live `:0` X11 display (LightDM greeter, i3 session, and i3lock) over a private TigerVNC Unix socket using the X11 MIT-SHM capture backend.
    * Clamps bidirectional TCP MSS on `CloudflareWARP` so RDP packets stay within 1024 bytes without fragmentation across constrained network layers.
    * Pairs with the user-session `xrdp-chansrv` and `pipewire-module-xrdp` units for clipboard, drive redirection, and audio.

  Options:
    services.xrdp.extended.port: TCP port for incoming RDP connections (default 3389).
    services.xrdp.extended.maxPacketSize: Maximum IPv4 TCP packet size in bytes on Mesh (default 1024; null disables MSS clamping).
    services.xrdp.extended.audio.enable: Whether to load PipeWire RDP audio redirection in the user session.

  Notes:
    * Accepts connections only over Cloudflare Mesh (`CloudflareWARP`); stays off until WARP is enrolled.
    * Users must belong to `xrdp-users`; root login and empty passwords are disabled.
*/
{ config, ... }:
let
  meshInterface = config.flake.lib.nixos._firewallMeshInterface;
  meshRange = config.flake.lib.nixos._cloudflareWarpMeshRange;

  XrdpModule =
    {
      config,
      lib,
      pkgs,
      hostName,
      metaOwner,
      ...
    }:
    let
      cfg = config.services.xrdp.extended;
      owner = config.users.users.${metaOwner.username};
      warpEnrolled = config.programs.cloudflare-warp.extended.enrolled;
      active = cfg.enable && warpEnrolled;
      bgColor = config.lib.stylix.colors.base00;

      consoleVnc = pkgs.writeShellApplication {
        name = "xrdp-console-vnc";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.tigervnc
        ];
        text = ''
          auth="/var/run/lightdm/root/:0"
          if [ ! -r "$auth" ]; then
            echo "xrdp-console-vnc: Xauthority $auth not readable" >&2
            exit 1
          fi
          rm -f /run/xrdp-console/vnc.sock
          export XAUTHORITY="$auth"
          exec x0vncserver \
            -display :0 \
            -rfbunixpath /run/xrdp-console/vnc.sock \
            -rfbunixmode 0660 \
            -UseIPv4=0 \
            -UseIPv6=0 \
            -SecurityTypes=None \
            -AlwaysShared=0 \
            -DisconnectClients=1 \
            -AcceptCutText=0 \
            -SendCutText=0 \
            -AcceptSetDesktopSize=0 \
            -UseSHM=1 \
            -FrameRate=60 \
            -PollingCycle=16
        '';
      };
    in
    {
      options.services.xrdp.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            Whether to run the xrdp live-console RDP server over Cloudflare Mesh.
            Stays off until the host is enrolled in Cloudflare WARP.
          '';
        };

        package = lib.mkPackageOption pkgs "xrdp" { };

        port = lib.mkOption {
          type = lib.types.port;
          default = 3389;
          description = "TCP port xrdp listens on over the Cloudflare Mesh interface.";
        };

        maxPacketSize = lib.mkOption {
          type = lib.types.nullOr (lib.types.ints.between 576 1500);
          default = 1024;
          description = ''
            Maximum IPv4 TCP packet size in bytes on the Cloudflare Mesh interface
            for xrdp traffic. Clamps TCP MSS in both directions to
            `maxPacketSize - 52` (IPv4 + TCP + TCP timestamp headers) so RDP
            segments avoid fragmentation across constrained network layers.
            Null disables MSS clamping.
          '';
        };

        audio.enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether to enable PipeWire RDP audio redirection in the user session.";
        };
      };

      config = lib.mkMerge [
        (lib.mkIf active {
          services.xrdp = {
            enable = true;
            inherit (cfg) package port;
            openFirewall = false;
            sslCert = "/var/lib/xrdp/cert.pem";
            sslKey = "/var/lib/xrdp/key.pem";
            extraConfDirCommands = ''
              substituteInPlace $out/xrdp.ini \
                --replace-fail "security_layer=negotiate" "security_layer=tls" \
                --replace-fail "autorun=" "autorun=Console" \
                --replace-fail "allow_multimon=true" "allow_multimon=false" \
                --replace-fail "#hidelogwindow=true" "hidelogwindow=true" \
                --replace-fail "#ls_title=My Login Title" "ls_title=${hostName}" \
                --replace-fail "ls_top_window_bg_color=003057" "ls_top_window_bg_color=${bgColor}" \
                --replace-fail "#EnableConsole=false" "EnableConsole=true" \
                --replace-fail "rail=true" "rail=false" \
                --replace-fail "xrdpvr=true" "xrdpvr=false"

              ${lib.getExe pkgs.perl} -i -ne 'print unless /^\[Xorg\]$/ .. /^$/' $out/xrdp.ini

              cat >> $out/xrdp.ini <<'EOF'

              [Console]
              name=Console
              lib=libvnc.so
              port=/run/xrdp-console/vnc.sock
              username=ask
              password=ask
              pamusername=same
              pampassword=same
              chansrvport=DISPLAY(0)
              disabled_encodings_mask=1
              EOF

              substituteInPlace $out/sesman.ini \
                --replace-fail "AllowRootLogin=true" "AllowRootLogin=false" \
                --replace-fail "TerminalServerUsers=tsusers" "TerminalServerUsers=xrdp-users" \
                --replace-fail "AlwaysGroupCheck=false" "AlwaysGroupCheck=true" \
                --replace-fail "#FuseRootReportMaxFree=true" "FuseRootReportMaxFree=true" \
                --replace-fail "#EnableConsole=false" "EnableConsole=true"
            '';
          };

          users.groups.xrdp-users = { };
          users.users.${metaOwner.username}.extraGroups = [ "xrdp-users" ];

          security.pam.services.xrdp-sesman.allowNullPassword = lib.mkForce false;

          networking.firewall.interfaces.${meshInterface}.allowedTCPPorts = [ cfg.port ];

          networking.nftables.tables.xrdp-mss = lib.mkIf (cfg.maxPacketSize != null) (
            let
              mss = cfg.maxPacketSize - 52;
            in
            {
              family = "inet";
              content = ''
                chain input {
                  type filter hook input priority mangle; policy accept;
                  iifname "${meshInterface}" tcp dport ${toString cfg.port} tcp flags syn / syn,rst tcp option maxseg size ${toString (mss + 1)}-65535 tcp option maxseg size set ${toString mss}
                }
                chain output {
                  type filter hook output priority mangle; policy accept;
                  oifname "${meshInterface}" tcp sport ${toString cfg.port} tcp flags syn / syn,rst tcp option maxseg size ${toString (mss + 1)}-65535 tcp option maxseg size set ${toString mss}
                }
              '';
            }
          );

          systemd.tmpfiles.rules = [
            "d /run/xrdp 0755 root xrdp -"
            "d /run/xrdp/${toString owner.uid} 2770 ${owner.name} xrdp -"
          ];

          systemd.services = {
            xrdp-tls-cert = {
              description = "Generate self-signed TLS certificate for xrdp";
              wantedBy = [ "xrdp.service" ];
              before = [ "xrdp.service" ];
              serviceConfig = {
                Type = "oneshot";
                StateDirectory = "xrdp";
                StateDirectoryMode = "0750";
                Group = "xrdp";
              };
              script = ''
                cert=/var/lib/xrdp/cert.pem
                key=/var/lib/xrdp/key.pem
                if [ ! -s "$cert" ] || [ ! -s "$key" ]; then
                  ${lib.getExe pkgs.openssl} req -x509 -newkey rsa:2048 -sha256 -nodes -days 3650 \
                    -subj "/CN=${hostName}.internal" \
                    -addext "subjectAltName=DNS:${hostName}.internal,DNS:${hostName}" \
                    -keyout "$key" -out "$cert"
                  chown root:xrdp "$key" "$cert"
                  chmod 0440 "$key" "$cert"
                fi
              '';
            };

            xrdp = {
              wants = [
                "xrdp-tls-cert.service"
                "xrdp-console-vnc.service"
              ];
              after = [
                "xrdp-tls-cert.service"
                "xrdp-console-vnc.service"
              ];
              serviceConfig = {
                IPAddressDeny = "any";
                IPAddressAllow = [
                  "localhost"
                  meshRange
                ];
              };
            };

            xrdp-console-vnc = {
              description = "TigerVNC live console bridge for xrdp";
              wantedBy = [ "multi-user.target" ];
              after = [ "display-manager.service" ];
              unitConfig.StartLimitIntervalSec = 0;
              serviceConfig = {
                ExecStart = lib.getExe consoleVnc;
                RuntimeDirectory = "xrdp-console";
                RuntimeDirectoryMode = "0750";
                Group = "xrdp";
                IPAddressDeny = "any";
                Restart = "always";
                RestartSec = "2s";
              };
            };
          };
        })

        (lib.mkIf (cfg.enable && !warpEnrolled) {
          warnings = [
            "xrdp is off on ${hostName} because Cloudflare WARP is not enrolled here, and xrdp runs over Mesh only."
          ];
        })
      ];
    };
in
{
  flake.nixosModules.apps.xrdp = XrdpModule;
}
