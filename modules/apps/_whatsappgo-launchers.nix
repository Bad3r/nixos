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
  daemon = pkgs.writeShellScript "whatsappd" (
    ''
      set -eu

      landrun=${landrun}
      whatsappd=${app.tools}/bin/whatsappd
      resolver=${resolver}
      ca_bundle=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt
      transfer=${transfer}

    ''
    + builtins.readFile ./_whatsappgo/daemon.sh
  );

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

  gui = pkgs.writeShellScript "whatsappgo" (
    ''
      set -eu

      landrun=${landrun}
      store_paths=${closure}/store-paths
      xauth=${xauth}
      linker=${pkgs.stdenv.cc.bintools.dynamicLinker}
      app=${app}
      transfer=${transfer}
      fonts=${fonts}

    ''
    + builtins.readFile ./_whatsappgo/gui.sh
  );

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

  mountTransfer = pkgs.writeShellScript "whatsappgo-transfer-mount" (
    ''
      set -eu

      setfacl=${lib.getExe' pkgs.acl "setfacl"}
      getent=${lib.getExe' pkgs.getent "getent"}
      coreutils=${lib.getBin pkgs.coreutils}/bin
      util_linux=${lib.getBin pkgs.util-linux}/bin
      transfer=${transfer}
      mount_root=${transferMountRoot}
      mount_point=${transferMount}
      owner_uid=${toString metaOwner.uid}
      owner_gid=${toString metaOwner.gid}

    ''
    + builtins.readFile ./_whatsappgo/mount-transfer.sh
  );

  unmountTransfer = pkgs.writeShellScript "whatsappgo-transfer-unmount" ''
    set -eu
    if ${lib.getExe' pkgs.util-linux "mountpoint"} -q ${transferMount}; then
      exec ${lib.getExe' pkgs.util-linux "umount"} ${transferMount}
    fi
  '';

  askpass = pkgs.writeShellScript "whatsappgo-askpass" ''
    exec ${lib.getExe pkgs.zenity} --password --title="WhatsAppGo (sudo)"
  '';

  # Never grant passwordless access to the account or its RPC socket.
  runClient =
    sudoFlags:
    lib.trim ''
      ${config.security.wrapperDir}/sudo -k ${sudoFlags} -- ${pkgs.systemd}/bin/systemd-run \
        --quiet --wait --pipe --collect --expand-environment=no --uid=whatsappgo \
        -p NoNewPrivileges=yes -p PrivateDevices=yes -p ProtectHome=yes \
        -p ProtectSystem=strict -p RestrictAddressFamilies=AF_UNIX \
        -p InaccessiblePaths=/var/lib/whatsappgo -p LimitCORE=0 \
        -p Requires=whatsappgo-transfer.service -p After=whatsappgo-transfer.service \
        -p Wants=whatsappgo.service -p After=whatsappgo.service
    '';
  desktop = pkgs.writeShellScriptBin "whatsappgo" (
    ''
      set -euo pipefail

      export SUDO_ASKPASS=${askpass}
      run_client=(
        ${runClient "--askpass"}
      )
      python=${pkgs.python3}/bin/python3
      awk=${pkgs.gawk}/bin/awk
      xauth=${xauth}
      owner_runtime=${ownerRuntime}
      transfer=${transfer}
      transfer_mount=${transferMount}
      gui=${gui}
      wayland=${wayland}
      notifications=${./_whatsappgo/notifications.py}
      notify_path=${pkgs.libnotify}/bin

    ''
    + builtins.readFile ./_whatsappgo/desktop.sh
  );
  control = pkgs.writeShellScriptBin "whatsappctl" (
    ''
      set -eu

      run_client=(
        ${runClient ""}
      )
      cat=${pkgs.coreutils}/bin/cat
      transfer=${transfer}
      transfer_mount=${transferMount}
      cli=${cli}

    ''
    + builtins.readFile ./_whatsappgo/control.sh
  );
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
        --replace-fail Exec=whatsappgo "Exec=$out/bin/whatsappgo"
    '';
  };
}
