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
  transferMountRoot = "/run/whatsappgo-transfer";
  transferMount = "${transferMountRoot}/mount";
  socket = "/run/whatsappgo/whatsappd.sock";
  xauth = "${pkgs.xauth}/bin/xauth";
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

  warpPath = [
    "programs"
    "cloudflare-warp"
    "extended"
    "enable"
  ];
  warp = lib.hasAttrByPath warpPath config && lib.getAttrFromPath warpPath config;
  # warp-svc recreates /etc/resolv.conf on every DNS change, and Landlock pins
  # file rules to inodes. The service overlays a fixed copy naming warp-svc's
  # local resolvers instead, so lookups fail closed while WARP is down.
  resolvConfext = pkgs.runCommandLocal "whatsappd-resolv-confext" { } ''
    mkdir -p "$out/etc/extension-release.d"
    printf 'nameserver %s\n' 127.0.2.2 127.0.2.3 > "$out/etc/resolv.conf"
    # systemd matches the release file name to the directory name.
    echo "ID=_any" > "$out/etc/extension-release.d/extension-release.$(basename "$out")"
  '';
  # resolved replaces the stub file on link changes. Landlock pins file rules to inodes.
  resolver =
    if warp then
      "/etc/resolv.conf"
    else if config.services.resolved.enable then
      "/run/systemd/resolve"
    else
      "/etc/resolv.conf";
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
    case $1 in
      wayland)
        rules+=(--env WAYLAND_SOCKET=0 --env QT_QPA_PLATFORM=wayland)
        ;;
      x11)
        [[ $2 =~ ^[0-9]+$ && $3 =~ ^(\.[0-9]+)?$ ]]
        cookies=/run/whatsappgo-ui/Xauthority
        (umask 077 && : >"$cookies")
        read -r cookie || true
        if [[ -n $cookie ]]; then
          # A socket-path display is number 0 to libxcb, so the entry matches any display.
          ${xauth} -q -f "$cookies" nmerge - <<<"ffff 0000  0000  $cookie"
        fi
        # Landrun's IPC scope refuses the abstract X socket with EPERM, and
        # libxcb falls back to the socket file only on ENOENT or ECONNREFUSED.
        socket=/tmp/.X11-unix/X$2
        # libxcb parses a socket path's screen suffix only from .1 to .9 onwards.
        screen=""
        if [[ -n $3 ]] && ((10#''${3#.} > 0)); then
          screen=.$((10#''${3#.}))
        fi
        rules+=(--unix "$socket" --env "DISPLAY=unix:$socket$screen" --env "XAUTHORITY=$cookies")
        rules+=(--env QT_QPA_PLATFORM=xcb --env QT_XCB_GL_INTEGRATION=none)
        ;;
      *)
        exit 64
        ;;
    esac
    # QT_FORCE_STDERR_LOGGING: Qt otherwise logs to journald, whose socket Landrun blocks.
    # QT_QPA_PLATFORMTHEME: the GTK and GNOME themes reach for the session bus and AT-SPI.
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
      --env LANG=C.UTF-8 --env QT_QUICK_BACKEND=software \
      --env QT_QUICK_CONTROLS_STYLE=Fusion --env WHATSAPPGO_MANAGED=1 \
      --env WHATSAPPGO_DISABLE_PROFILE_MONITORS=1 \
      --env QT_FORCE_STDERR_LOGGING=1 --env QT_QPA_PLATFORMTHEME=generic \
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
            # The title is plain text. The body is markup, and notify-send decodes
            # its backslash escapes.
            subprocess.run(
                ["${pkgs.libnotify}/bin/notify-send", "--app-name=WhatsAppGo", "--",
                 title[:256], html.escape(body[:2048]).replace("\\", "\\\\")],
                check=True, timeout=5,
            )
        except (ValueError, TypeError, subprocess.SubprocessError) as error:
            print("WhatsAppGo notification failed:", type(error).__name__, file=sys.stderr)
  '';

  mountTransfer = pkgs.writeShellScript "whatsappgo-transfer-mount" ''
    set -eu
    # Strip any legacy default ACL from earlier setups so UMask=0077 applies cleanly.
    ${lib.getExe' pkgs.acl "setfacl"} -b ${transfer}
    if ${lib.getExe' pkgs.util-linux "mountpoint"} -q ${transferMount}; then
      exit 0
    fi
    ${lib.getExe' pkgs.coreutils "install"} -d -m 0700 ${transferMountRoot} ${transferMount}
    app_uid=$(${lib.getExe' pkgs.coreutils "id"} -u whatsappgo)
    app_gid=$(${lib.getExe' pkgs.coreutils "id"} -g whatsappgo)
    transfer_gid=$(${lib.getExe' pkgs.getent "getent"} group whatsappgo-transfer | ${lib.getExe' pkgs.coreutils "cut"} -d: -f3)
    exec ${lib.getExe' pkgs.util-linux "mount"} --bind \
      --map-users "0:0:1" \
      --map-users "${toString metaOwner.uid}:$app_uid:1" \
      --map-groups "${toString metaOwner.gid}:$app_gid:1" \
      --map-groups "$transfer_gid:$transfer_gid:1" \
      -o nodev,nosuid,noexec \
      ${transfer} ${transferMount}
  '';

  unmountTransfer = pkgs.writeShellScript "whatsappgo-transfer-unmount" ''
    set -eu
    if ${lib.getExe' pkgs.util-linux "mountpoint"} -q ${transferMount}; then
      exec ${lib.getExe' pkgs.util-linux "umount"} ${transferMount}
    fi
  '';

  # Never grant passwordless access to the account or its RPC socket.
  runClient = lib.trim ''
    ${config.security.wrapperDir}/sudo -k -- ${pkgs.systemd}/bin/systemd-run \
      --quiet --wait --pipe --collect --expand-environment=no --uid=whatsappgo \
      -p NoNewPrivileges=yes -p PrivateDevices=yes -p ProtectHome=yes \
      -p ProtectSystem=strict -p RestrictAddressFamilies=AF_UNIX \
      -p InaccessiblePaths=/var/lib/whatsappgo -p LimitCORE=0 \
      -p Requires=whatsappgo-transfer.service -p After=whatsappgo-transfer.service \
      -p Wants=whatsappgo.service -p After=whatsappgo.service
  '';
  desktop = pkgs.writeShellScriptBin "whatsappgo" ''
    set -euo pipefail
    connect=()
    cookie=""
    if [[ ''${WAYLAND_DISPLAY:-} =~ ^wayland-[0-9]+$ ]]; then
      connect=(${pkgs.python3}/bin/python3 -I ${wayland})
      session=(wayland)
    elif [[ ''${DISPLAY:-} =~ ^:([0-9]+)(\.[0-9]+)?$ ]]; then
      # Any X11 client can read other windows and inject input. Accepted until
      # the Wayland migration (#539).
      session=(x11 "''${BASH_REMATCH[1]}" "''${BASH_REMATCH[2]}")
      cookie=$(${xauth} nlist "$DISPLAY" | ${pkgs.gawk}/bin/awk 'NR == 1 { print $(NF - 3), $(NF - 2), $(NF - 1), $NF }')
    else
      echo "WhatsAppGo requires a Wayland or local X11 session." >&2
      exit 1
    fi
    audio=()
    if [[ -S ${ownerRuntime}/pulse/native ]]; then
      audio=(-p BindReadOnlyPaths=${ownerRuntime}/pulse/native:/run/whatsappgo-pulse)
    fi
    # The Wayland connector replaces stdin with the display socket.
    "''${connect[@]}" ${runClient} \
      "''${audio[@]}" -p UMask=0077 -p WorkingDirectory=${transfer} \
      -p 'ReadWritePaths=/run/whatsappgo-ui /var/lib/whatsappgo-ui /var/cache/whatsappgo-ui' \
      -p BindPaths=${transferMount}:${transfer} \
      -- ${gui} "''${session[@]}" <<<"$cookie" | ${pkgs.python3}/bin/python3 -I ${notifications}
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
    } | ${runClient} -p WorkingDirectory=${transfer} -p BindReadOnlyPaths=${transferMount}:${transfer} -- ${cli}
  '';
in
{
  inherit
    daemon
    mountTransfer
    unmountTransfer
    transferMount
    ;
  resolvConfext = if warp then resolvConfext else null;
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
