{
  lib,
  stdenv,
  buildGoModule,
  fetchFromGitHub,
  cmake,
  ninja,
  pkg-config,
  qt6,
  kdePackages,
  libwebp,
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

  tools = buildGoModule {
    pname = "whatsappgo-tools";
    inherit version src;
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
  inherit version src;

  patches = [
    ./desktop.patch
    ./managed-desktop.patch
  ];

  nativeBuildInputs = [
    cmake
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

  preConfigure = ''
    ln -s ${tools}/bin bin
  '';
  cmakeDir = "../desktop";
  cmakeFlags = [
    "-DBUILD_TESTING=OFF"
    "-DWHATSAPPGO_REQUIRE_WEBP=ON"
  ];

  passthru = {
    inherit tools;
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
