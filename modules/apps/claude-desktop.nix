/*
  Package: claude-desktop
  Description: Official desktop application for Claude.
  Homepage: https://claude.ai/
  Documentation: https://support.claude.com/en/articles/10065433-installing-claude-for-desktop
  Repository: nil

  Summary:
    * Provides Claude chat, Cowork, and Claude Code sessions with MCP server and desktop extension support.

  Notes:
    * MCP servers run with the system PATH.
    * Cowork needs read-write /dev/kvm and /dev/vhost-vsock.
    * Stores secrets in GNOME Keyring.
    * Draws the tray icon as the Claude spark in the bar's status text color.
    * Sends claude.ai traffic through a local filter that refuses the device check and report endpoints.
*/
{ inputs, ... }:
{
  flake.nixosModules.apps.claude-desktop =
    {
      config,
      lib,
      pkgs,
      metaOwner,
      ...
    }:
    let
      cfg = config.programs.claude-desktop.extended;
      owner = metaOwner.username;
      # Tray glyph in the bar's status text color.
      trayIcon = config.lib.stylix.colors {
        template = builtins.replaceStrings [ "{{base05-hex}}" ] [ "{{base04-hex}}" ] (
          builtins.readFile ../stylix/icons/claude-spark.svg.mustache
        );
        extension = ".svg";
      };
      themedPackage = cfg.package.override {
        overrideUnwrapped =
          unwrapped:
          unwrapped.overrideAttrs (old: {
            postInstall = (old.postInstall or "") + ''
              resources="$out/lib/claude-desktop/resources"
              size=256
              glyphSize="$((size * 11 / 16))"
              offset="$(((size - glyphSize) / 2))"
              ${pkgs.librsvg}/bin/rsvg-convert \
                --page-width "$size" \
                --page-height "$size" \
                --width "$glyphSize" \
                --height "$glyphSize" \
                --left "$offset" \
                --top "$offset" \
                --keep-aspect-ratio \
                ${trayIcon} > "$resources/TrayIconLinux.png"
              # The app picks one of the two by desktop theme.
              cp "$resources/TrayIconLinux.png" "$resources/TrayIconLinux-Dark.png"
            '';
          });
      };

      filter = cfg.requestFilter;
      filterUnit = "claude-desktop-filter";

      filterService = import ../agents/_request-filter.nix {
        inherit lib pkgs;
        name = filterUnit;
        inherit (filter) port;
        hosts = [ "claude.ai" ];
        refusedPaths = [
          "/device_check_token$"
          # Crash reports, error reports and session records.
          "^/api/landfill(/|$)"
        ];
        discardedPaths = [
          # Performance monitoring. After a refusal the page sends it straight to Datadog.
          "^/api/[^/]+/rum(/|$)"
          # Usage events.
          "^/api/event_logging(/|$)"
        ];
      };

      # No DIRECT fallback: claude.ai fails to load while the filter is down.
      proxyAutoConfig = pkgs.writeText "claude-desktop-filter.pac" ''
        function FindProxyForURL(url, host) {
          ${lib.optionalString filter.blockSift ''
            // Nothing listens on this port.
            if (host === "s-cdn.anthropic.com") return "PROXY 127.0.0.1:9";
          ''}
          return host === "claude.ai" ? "PROXY 127.0.0.1:${toString filter.port}" : "DIRECT";
        }
      '';

      # Only this app sees the filter's certificate: its store covers the user's own inside the
      # app's mount namespace.
      filterLauncher = pkgs.writeShellScript "claude-desktop-filtered" ''
        set -euo pipefail
        store="''${XDG_STATE_HOME:-$HOME/.local/state}/${filterUnit}/nssdb"
        if ! ${pkgs.systemd}/bin/systemctl --user start ${filterUnit}.service; then
          echo "claude-desktop: the local filter did not start (systemctl --user status ${filterUnit})" >&2
          exit 1
        fi
        ${pkgs.coreutils}/bin/mkdir -p "$HOME/.pki/nssdb"
        pac="$(${pkgs.coreutils}/bin/base64 -w0 ${proxyAutoConfig})"
        exec ${lib.getExe pkgs.bubblewrap} --dev-bind / / --bind "$store" "$HOME/.pki/nssdb" -- \
          ${lib.getExe' themedPackage "claude-desktop"} \
          "--proxy-pac-url=data:application/x-ns-proxy-autoconfig;base64,$pac" "$@"
      '';

      package = pkgs.symlinkJoin {
        inherit (themedPackage) name;
        paths = [ themedPackage ];
        nativeBuildInputs = [ pkgs.makeWrapper ];
        postBuild = ''
          ${lib.optionalString filter.enable ''
            ln -sf ${filterLauncher} $out/bin/claude-desktop
          ''}
          wrapProgram $out/bin/claude-desktop \
            --prefix PATH : ${lib.makeBinPath [ pkgs.qemu_kvm ]} \
            --add-flags --password-store=gnome-libsecret ${lib.optionalString cfg.globalPrivacyControl "--add-flags --enable-features=GlobalPrivacyControlForce"}
        '';
      };
    in
    {
      options.programs.claude-desktop.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable Claude Desktop.";
        };

        package = lib.mkOption {
          type = lib.types.package;
          default = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.claude-desktop;
          defaultText = lib.literalExpression "inputs.llm-agents.packages.\${system}.claude-desktop";
          description = "The Claude Desktop package to use.";
        };

        globalPrivacyControl = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether pages in the app see the Global Privacy Control opt-out signal.";
        };

        requestFilter = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = ''
              Whether to send the app's claude.ai traffic through a local mitmproxy that refuses
              the device check endpoint and the crash and session reports. The filter sees that traffic decrypted.
            '';
          };

          port = lib.mkOption {
            type = lib.types.port;
            default = 18093;
            description = "Loopback port of the local filter.";
          };

          blockSift = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = ''
              Whether to keep the app from loading the Sift fraud check that runs before sign-in.
              Applies only while the filter is enabled.
            '';
          };
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ package ];

        boot.kernelModules = [ "vhost_vsock" ];

        users.users.${owner}.extraGroups = lib.mkAfter [ "kvm" ];

        # Started by the launcher.
        systemd.user.services.${filterUnit} = lib.mkIf filter.enable {
          description = "Local request filter for Claude Desktop";
          inherit (filterService) serviceConfig;
        };
      };
    };
}
