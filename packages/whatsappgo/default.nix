{
  lib,
  stdenv,
  applyPatches,
  buildGoModule,
  fetchFromGitHub,
  cmake,
  ninja,
  pkg-config,
  qt6,
  kdePackages,
  libwebp,
  librsvg,
  themedIcon ? null,
  themedTrayIcon ? null,
}:

let
  pin = lib.importJSON ./hashes.json;
  inherit (pin) version;
  src = fetchFromGitHub {
    owner = "shukiv";
    repo = "whatsappgo";
    tag = "v${version}";
    hash = pin.srcHash;
  };

  # A hunk applied with fuzz can land in unrelated code.
  patchFlags = [
    "-p1"
    "-F0"
  ];

  # update.py builds this to check the desktop patches without compiling Qt.
  desktopSrc = applyPatches {
    name = "whatsappgo-desktop-source-${version}";
    inherit src patchFlags;
    patches = [
      ./desktop.patch
      ./managed-desktop.patch
      ./icons.patch
    ];
  };

  readOcticon =
    name: size: fill:
    let
      text = builtins.readFile (../../modules/lib/octicons + "/${name}-${toString size}.svg");
    in
    builtins.replaceStrings [ "<svg " ] [ ''<svg fill="${fill}" '' ] text;
  defaultAppIcon = builtins.toFile "whatsappgo-app-icon.svg" (readOcticon "chat" 24 "#bbbebf");
  defaultTrayIcon = builtins.toFile "whatsappgo-tray-icon.svg" (readOcticon "chat" 24 "#8c8c8c");
  appIcon = if themedIcon != null then themedIcon else defaultAppIcon;
  trayIcon = if themedTrayIcon != null then themedTrayIcon else defaultTrayIcon;

  iconSizes = [
    16
    22
    24
    32
    48
    64
    128
    256
    512
  ];

  tools = buildGoModule {
    pname = "whatsappgo-tools";
    inherit version src patchFlags;
    inherit (pin) vendorHash;
    patches = [
      ./daemon.patch
      ./transfers.patch
    ];
    env.CGO_ENABLED = "0";
    subPackages = [
      "cmd/whatsappd"
      "cmd/whatsappctl"
    ];
    ldflags = [
      "-s"
      "-w"
      "-X main.version=v${version}"
    ];
  };
in
stdenv.mkDerivation {
  pname = "whatsappgo";
  inherit version;
  src = desktopSrc;

  nativeBuildInputs = [
    cmake
    librsvg
    ninja
    pkg-config
    qt6.wrapQtAppsHook
  ];
  buildInputs = [
    qt6.qtbase
    qt6.qtdeclarative
    qt6.qtmultimedia
    qt6.qtsvg
    qt6.qtimageformats
    kdePackages.qqc2-desktop-style
    libwebp
  ];

  postPatch = ''
    padSvg() {
      local input="$1"
      local output="$2"
      # Strip the XML declaration so desktopentry.cpp's startsWith("<svg") check holds.
      rsvg-convert \
        --format svg \
        --page-width 24 \
        --page-height 24 \
        --width 16.5 \
        --height 16.5 \
        --left 3.75 \
        --top 3.75 \
        --keep-aspect-ratio \
        "$input" | sed '1{/^<?xml/d;}' > "$output"
    }

    padSvg ${appIcon} assets/org.whatsappgo.Desktop.svg
    padSvg ${trayIcon} assets/org.whatsappgo.Tray.svg
  '';

  preConfigure = ''
    ln -s ${tools}/bin bin
  '';
  cmakeDir = "../desktop";
  cmakeFlags = [
    "-DBUILD_TESTING=OFF"
    "-DWHATSAPPGO_REQUIRE_WEBP=ON"
  ];

  postInstall = ''
    renderIcon() {
      local size="$1"
      local input="$2"
      local output="$3"
      local glyphSize="$((size * 11 / 16))"
      local offset="$(((size - glyphSize) / 2))"

      mkdir -p "$(dirname "$output")"
      rsvg-convert \
        --page-width "$size" \
        --page-height "$size" \
        --width "$glyphSize" \
        --height "$glyphSize" \
        --left "$offset" \
        --top "$offset" \
        --keep-aspect-ratio \
        "$input" > "$output"
    }

    for size in ${lib.escapeShellArgs (map toString iconSizes)}; do
      renderIcon "$size" ${appIcon} "$out/share/icons/hicolor/''${size}x''${size}/apps/org.whatsappgo.Desktop.png"
    done
  '';

  passthru = {
    inherit desktopSrc tools;
    updateScript = ./update.py;
  };

  meta = {
    description = "Unofficial native WhatsApp client with a Qt desktop and Go backend";
    homepage = "https://github.com/shukiv/whatsappgo";
    changelog = "https://github.com/shukiv/whatsappgo/releases/tag/v${version}";
    license = lib.licenses.gpl3Only;
    mainProgram = "whatsappgo";
    platforms = lib.platforms.linux;
  };
}
