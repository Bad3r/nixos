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
    * Sends claude.ai traffic through a local filter that refuses the device check endpoint.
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

      filter = cfg.deviceCheckFilter;
      filterUnit = "claude-desktop-filter";

      # 403 rather than a dropped connection: the page retries a dropped one hourly, a refusal daily.
      filterAddon = pkgs.writeText "device-check-filter.py" ''
        import re
        from urllib.parse import unquote

        from mitmproxy import http

        REFUSED = re.compile(r"/device_check_token/*$", re.IGNORECASE)


        def refused(flow: http.HTTPFlow) -> bool:
            return REFUSED.search(unquote(flow.request.path.split("?", 1)[0])) is not None


        def requestheaders(flow: http.HTTPFlow) -> None:
            if not refused(flow):
                flow.request.stream = True


        def request(flow: http.HTTPFlow) -> None:
            if refused(flow):
                flow.response = http.Response.make(403, b"{}", {"content-type": "application/json"})


        def responseheaders(flow: http.HTTPFlow) -> None:
            flow.response.stream = True
      '';

      # The root signs one claude.ai certificate and its key is never kept, so nothing on disk can
      # issue another.
      filterCertificates = pkgs.writeShellApplication {
        name = "claude-desktop-filter-certificates";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.nssTools
          pkgs.openssl
        ];
        text = ''
          umask 077
          cd "$STATE_DIRECTORY"
          if [ -d nssdb ] && openssl x509 -checkend 2592000 -noout -in claude.ai.pem >/dev/null 2>&1; then
            exit 0
          fi

          # A private temp dir of the unit, removed when the unit stops.
          work="$(mktemp -d)"
          openssl ecparam -name prime256v1 -genkey -noout -out "$work/root.key"
          openssl req -x509 -new -key "$work/root.key" -out "$work/root.pem" -days 397 \
            -subj "/CN=claude-desktop local filter" \
            -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
            -addext "keyUsage=critical,keyCertSign" \
            -addext "nameConstraints=critical,permitted;DNS:claude.ai"
          openssl ecparam -name prime256v1 -genkey -noout -out "$work/leaf.key"
          openssl req -new -key "$work/leaf.key" -subj "/CN=claude.ai" -out "$work/leaf.csr"
          printf '%s\n' "subjectAltName=DNS:claude.ai" "extendedKeyUsage=serverAuth" \
            "basicConstraints=critical,CA:FALSE" >"$work/leaf.ext"
          openssl x509 -req -in "$work/leaf.csr" -CA "$work/root.pem" -CAkey "$work/root.key" \
            -days 397 -extfile "$work/leaf.ext" -out "$work/leaf.pem"
          shred -u "$work/root.key"

          mkdir -p nssdb
          [ -e nssdb/cert9.db ] || certutil -N -d sql:nssdb --empty-password
          while certutil -D -d sql:nssdb -n claude-desktop-filter 2>/dev/null; do :; done
          certutil -A -d sql:nssdb -n claude-desktop-filter -t C,, -i "$work/root.pem"
          cat "$work/leaf.key" "$work/leaf.pem" "$work/root.pem" >claude.ai.pem.new
          mv claude.ai.pem.new claude.ai.pem
        '';
      };

      # `systemctl start` returns only once the filter accepts connections.
      filterReady = pkgs.writeShellScript "claude-desktop-filter-ready" ''
        for _ in {1..100}; do
          (: </dev/tcp/127.0.0.1/${toString filter.port}) 2>/dev/null && exit 0
          ${pkgs.coreutils}/bin/sleep 0.1
        done
        echo "filter did not open port ${toString filter.port}" >&2
        exit 1
      '';

      # No DIRECT fallback: claude.ai fails to load while the filter is down.
      proxyAutoConfig = pkgs.writeText "claude-desktop-filter.pac" ''
        function FindProxyForURL(url, host) {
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

        deviceCheckFilter = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = ''
              Whether to send the app's claude.ai traffic through a local mitmproxy that refuses
              the device check endpoint. The filter sees that traffic decrypted.
            '';
          };

          port = lib.mkOption {
            type = lib.types.port;
            default = 18093;
            description = "Loopback port of the local filter.";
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
          serviceConfig = {
            StateDirectory = filterUnit;
            StateDirectoryMode = "0700";
            PrivateTmp = true;
            NoNewPrivileges = true;
            UMask = "0077";
            ExecStartPre = lib.getExe filterCertificates;
            ExecStart = lib.concatStringsSep " " [
              (lib.getExe' pkgs.mitmproxy "mitmdump")
              "--quiet"
              "--set flow_detail=0"
              "--set confdir=%S/${filterUnit}/mitmproxy"
              "--listen-host 127.0.0.1"
              "--listen-port ${toString filter.port}"
              "--allow-hosts ^claude\\\\.ai(:443)?$$"
              "--certs claude.ai=%S/${filterUnit}/claude.ai.pem"
              "--scripts ${filterAddon}"
            ];
            ExecStartPost = filterReady;
            Restart = "on-failure";
            RestartSec = 1;
          };
        };
      };
    };
}
