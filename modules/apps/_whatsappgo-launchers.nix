{
  config,
  lib,
  pkgs,
  metaOwner,
}:
let
  app = config.programs.whatsappgo.extended.package;
  landrun = lib.getExe config.programs.landrun.extended.package;
  ownerRuntime = "/run/user/${toString metaOwner.uid}";
  transfer = "/var/lib/whatsappgo-transfer";
  socket = "/run/whatsappgo/whatsappd.sock";
  fonts = pkgs.makeFontsConf {
    fontDirectories = [
      pkgs.noto-fonts
      pkgs.noto-fonts-color-emoji
    ];
    impureFontDirectories = [ ];
    includes = [ ];
  };
  closure = pkgs.closureInfo {
    rootPaths = [
      app
      fonts
    ];
  };

  # resolved replaces the stub file on link changes. Landlock pins file rules to inodes.
  resolver = if config.services.resolved.enable then "/run/systemd/resolve" else "/etc/resolv.conf";
  daemon = pkgs.writeShellScript "whatsappd" ''
    set -eu
    timezone=()
    if [[ -e /etc/localtime ]]; then
      timezone=(--ro /etc/localtime)
    fi
    exec ${landrun} "''${timezone[@]}" \
      --rox ${app.tools}/bin/whatsappd \
      --ro /etc/hosts --ro ${resolver} \
      --ro ${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt \
      --ro /var/cache/whatsappgo-ui --rw ${transfer} \
      --rw /var/lib/whatsappgo --rw /var/cache/whatsappgo \
      --rw /run/whatsappgo --unix /run/whatsappgo \
      --env HOME=/var/lib/whatsappgo --env XDG_DATA_HOME=/var/lib \
      --env XDG_CACHE_HOME=/var/cache --env XDG_RUNTIME_DIR=/run \
      --env TMPDIR=/var/cache/whatsappgo \
      --env SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt \
      --connect-tcp 443 --connect-tcp 53 --connect-udp 53 \
      -- ${app.tools}/bin/whatsappd --notifications=false
  '';

  cli = pkgs.writeShellScript "whatsappctl" ''
    set -eu
    IFS= read -r -d "" count
    [[ $count =~ ^[0-9]+$ ]]
    args=()
    for ((i = 0; i < count; i++)); do
      IFS= read -r -d "" arg
      args+=("$arg")
    done
    exec ${landrun} --rox ${app.tools}/bin/whatsappctl \
      --unix ${socket} --ro ${transfer} \
      --env HOME=/var/lib/whatsappgo-ui --env XDG_RUNTIME_DIR=/run \
      -- ${app.tools}/bin/whatsappctl "''${args[@]}"
  '';

  gui = pkgs.writeShellScript "whatsappgo" ''
    set -eu
    rules=()
    if [[ -e /etc/localtime ]]; then
      rules+=(--ro /etc/localtime)
    fi
    while read -r path; do
      rules+=(--ro "$path")
    done < ${closure}/store-paths
    if test -S /run/whatsappgo-pulse; then
      rules+=(--unix /run/whatsappgo-pulse --env PULSE_SERVER=unix:/run/whatsappgo-pulse)
    fi
    exec ${landrun} "''${rules[@]}" \
      --rox ${pkgs.stdenv.cc.bintools.dynamicLinker} \
      --rox ${app}/bin/whatsappgo --rox ${app}/bin/.whatsappgo-wrapped \
      --ro /dev/urandom --rw /dev/null \
      --rw /var/lib/whatsappgo-ui --rw /var/cache/whatsappgo-ui \
      --rw /run/whatsappgo-ui --unix /run/whatsappgo-ui \
      --ro /var/cache/whatsappgo/media --rw ${transfer} \
      --unix /run/whatsappgo \
      --env HOME=/var/lib/whatsappgo-ui --env XDG_RUNTIME_DIR=/run/whatsappgo-ui \
      --env XDG_CACHE_HOME=/var/cache/whatsappgo-ui --env TMPDIR=/var/cache/whatsappgo-ui \
      --env XDG_DATA_DIRS=${app}/share --env FONTCONFIG_FILE=${fonts} \
      --env LANG=C.UTF-8 --env WAYLAND_SOCKET=0 \
      --env QT_QPA_PLATFORM=wayland --env QT_QUICK_BACKEND=software \
      --env QT_QUICK_CONTROLS_STYLE=Fusion --env WHATSAPPGO_MANAGED=1 \
      --env WHATSAPPGO_DISABLE_PROFILE_MONITORS=1 \
      -- ${app}/bin/whatsappgo
  '';

  # Connect before changing uid. The compositor can keep its private socket mode.
  wayland = pkgs.writeText "whatsappgo-wayland.py" ''
    import os
    import socket
    import sys

    display = socket.socket(socket.AF_UNIX)
    display.connect("${ownerRuntime}/" + os.environ["WAYLAND_DISPLAY"])
    os.dup2(display.fileno(), 0)
    os.execv(sys.argv[1], sys.argv[1:])
  '';

  # A session-bus connection would also expose unrelated desktop services.
  notifications = pkgs.writeText "whatsappgo-notifications.py" ''
    import html
    import json
    import subprocess
    import sys

    for line in sys.stdin:
        try:
            title, body = json.loads(line)
            if not isinstance(title, str) or not isinstance(body, str):
                raise ValueError("unexpected notification")
            subprocess.run(
                ["${pkgs.libnotify}/bin/notify-send", "--app-name=WhatsAppGo", "--",
                 html.escape(title[:256]), html.escape(body[:2048])],
                check=True, timeout=5,
            )
        except (ValueError, TypeError, subprocess.SubprocessError) as error:
            print("WhatsAppGo notification failed:", type(error).__name__, file=sys.stderr)
  '';

  # Never grant passwordless access to the account or its RPC socket.
  runClient = lib.trim ''
    ${config.security.wrapperDir}/sudo -k -- ${pkgs.systemd}/bin/systemd-run \
      --quiet --wait --pipe --collect --expand-environment=no --uid=whatsappgo \
      -p NoNewPrivileges=yes -p PrivateDevices=yes -p ProtectHome=yes \
      -p ProtectSystem=strict -p RestrictAddressFamilies=AF_UNIX \
      -p InaccessiblePaths=/var/lib/whatsappgo -p LimitCORE=0 \
      -p Wants=whatsappgo.service -p After=whatsappgo.service
  '';
  desktop = pkgs.writeShellScriptBin "whatsappgo" ''
    set -euo pipefail
    [[ ''${WAYLAND_DISPLAY:-} =~ ^wayland-[0-9]+$ ]] || {
      echo "WhatsAppGo requires a Wayland session." >&2
      exit 1
    }
    audio=()
    if [[ -S ${ownerRuntime}/pulse/native ]]; then
      audio=(-p BindReadOnlyPaths=${ownerRuntime}/pulse/native:/run/whatsappgo-pulse)
    fi
    ${pkgs.python3}/bin/python3 -I ${wayland} ${runClient} \
      "''${audio[@]}" -p UMask=0007 -p WorkingDirectory=${transfer} \
      -p 'ReadWritePaths=/run/whatsappgo-ui /var/lib/whatsappgo-ui /var/cache/whatsappgo-ui ${transfer}' \
      -- ${gui} | ${pkgs.python3}/bin/python3 -I ${notifications}
  '';
  control = pkgs.writeShellScriptBin "whatsappctl" ''
    set -eu
    # Finish reading the terminal before sudo can prompt on the same tty.
    input=()
    if [[ -t 0 && ''${!#} == - ]]; then
      printf 'Enter WhatsAppGo input, then press Ctrl-D on a new line before authenticating.\n' >&2
      mapfile input
    fi
    # Keep message text and recipients out of sudo and systemd unit logs.
    {
      printf '%s\0' "$#"
      if (( $# )); then
        printf '%s\0' "$@"
      fi
      if [[ -t 0 ]]; then
        printf '%s' "''${input[@]}"
      else
        ${pkgs.coreutils}/bin/cat
      fi
    } | ${runClient} -p WorkingDirectory=${transfer} -- ${cli}
  '';
in
{
  inherit daemon;
  clients = pkgs.symlinkJoin {
    name = "whatsappgo-isolated-${app.version}";
    paths = [
      desktop
      control
    ];
    postBuild = ''
      mkdir -p "$out/share/applications"
      ln -s ${app}/share/icons "$out/share/icons"
      substitute ${app}/share/applications/org.whatsappgo.Desktop.desktop \
        "$out/share/applications/org.whatsappgo.Desktop.desktop" \
        --replace-fail Terminal=false Terminal=true \
        --replace-fail Exec=whatsappgo "Exec=$out/bin/whatsappgo"
    '';
  };
}
