{
  lib,
  stdenv,
  fetchurl,
  unzip,
  autoPatchelfHook,
  jq,
  makeWrapper,
  patchelfUnstable,
  python3,
  python3Packages,
  alsa-lib,
  curl,
  dbus-glib,
  gtk3,
  libgbm,
  libglvnd,
  libva,
  libxtst,
  pciutils,
  pipewire,
  udev,
}:

let
  pin = lib.importJSON ./hashes.json;
  # dlopened at run time, as wrapFirefox provides them: GL for the software
  # renderer on Xvfb, VA-API, PCI and udev probing, PipeWire.
  runtimeLibraries = [
    curl
    libgbm
    libglvnd
    libva
    pciutils
    pipewire
    udev
  ];
in
stdenv.mkDerivation (finalAttrs: {
  pname = "camoucat";
  inherit (pin) version;

  src = fetchurl {
    url = "https://github.com/daijro/camoucat/releases/download/v${finalAttrs.version}/camoucat-${finalAttrs.version}-lin.x86_64.zip";
    hash = pin.srcHash;
  };

  sourceRoot = ".";
  unpackCmd = "unzip -q $curSrc -d camoucat";

  nativeBuildInputs = [
    unzip
    autoPatchelfHook
    jq
    makeWrapper
    patchelfUnstable
    python3
  ];

  buildInputs = [
    alsa-lib
    dbus-glib
    gtk3
    libxtst
  ];

  # Firefox's relrhack processes relocations from a fixed offset.
  patchelfFlags = [ "--no-clobber-old-sections" ];

  dontConfigure = true;
  dontBuild = true;

  # A Linux fingerprint reads only the font groups groups.json lists for
  # "lin" (the launcher's _generate_fontconfig); the macOS- and
  # Windows-only groups are dropped, and the build fails if Linux reads one.
  installPhase = ''
    runHook preInstall
    mkdir -p $out/lib $out/bin
    jq -e '.readBy.lin - ["L", "LM", "LMW", "LW"] == []' camoucat/fonts/groups.json
    # uBlock Origin's filter lists stay as bundled: the add-on's own default.
    grep -q "autoUpdate: false," camoucat/addons/UBO/js/background.js
    rm -r camoucat/fonts/{M,MW,W}
    cp -r camoucat $out/lib/camoucat
    ln -s $out/lib/camoucat/camoucat $out/bin/camoucat
    runHook postInstall
  '';

  # Beside the binary, so Firefox still finds its files next to it.
  postFixup = ''
    for exe in camoucat camoucat-bin; do
      wrapProgram $out/lib/camoucat/$exe \
        --prefix LD_LIBRARY_PATH : ${lib.makeLibraryPath runtimeLibraries}
    done
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    grep -qx "Version=${finalAttrs.version}" $out/lib/camoucat/application.ini
    HOME=$TMPDIR $out/lib/camoucat/camoucat --version
    python3 ${./check-profile.py} $out/bin/camoucat
    ${python3.withPackages (ps: [ ps.playwright ])}/bin/python3 ${./check-downloads.py} \
      $out/lib/camoucat/camoucat-bin
    runHook postInstallCheck
  '';

  passthru = {
    # What Camoucat's launcher starts on Linux (camoucore's product.launch_files).
    executable = "${finalAttrs.finalPackage}/lib/camoucat/camoucat-bin";
    python = python3Packages.callPackage ./python.nix {
      # The jq program, not python3Packages' binding of the same name.
      inherit jq pin;
      camoucat = finalAttrs.finalPackage;
    };
    updateScript = ./update.py;
  };

  meta = {
    description = "Firefox build that spoofs a consistent device fingerprint, driven through Playwright";
    homepage = "https://camoubrowser.com/";
    changelog = "https://github.com/daijro/camoucat/releases/tag/v${finalAttrs.version}";
    # The browser is MPL-2.0 and the bundled uBlock Origin GPL-3.0-or-later.
    # The Linux font groups add their own licenses, and Adobe's Kozuka
    # Mincho and Gothic Pr6N and Myriad Pro, which are not free.
    license = with lib.licenses; [
      mpl20
      gpl3Plus
      unfree
      ofl
      asl20
      ufl
      gpl2Only
      agpl3Only
      bitstreamVera
      cc-by-40
      arphicpl
      mit
    ];
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "camoucat";
  };
})
