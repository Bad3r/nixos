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
  zip,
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
    zip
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

    # Playwright 1.65 and 1.66 send downloadOptions.legacyInterceptor, which this
    # Juggler accepts but ignores (daijro/camoucat#1171). The patch ports Playwright's
    # Juggler download manager, so false takes the Downloads API path and true
    # the old interceptor. Older Playwright omits the field and also takes the
    # Downloads API path. Rebase the patch when upstream changes these files, and
    # drop it once a release carries the port.
    # omni.ja keeps its central directory up front; unzip reads it with exit 2.
    unzip -q camoucat/omni.ja -d omni 2>unzip.log && unzip_status=0 || unzip_status=$?
    if [ "$unzip_status" -ne 0 ]; then
      if [ "$unzip_status" -ne 2 ] || grep -vE 'extra bytes at beginning or within zipfile|attempting to process anyway|reported length of central directory is|bytes too long \(Atari STZip|zipfile\?\)\.  Compensating' unzip.log; then
        cat unzip.log >&2
        exit 1
      fi
    fi
    [ "$(find omni -type f | wc -l)" -eq "$(unzip -Z1 camoucat/omni.ja 2>/dev/null | grep -vc '/$')" ]
    patch -d omni -p1 --fuzz=0 --no-backup-if-mismatch < ${./juggler-download-manager.patch}
    rm camoucat/omni.ja
    (cd omni && find . -exec touch -h -d @1262304000 {} + && find . -type f | LC_ALL=C sort | zip -q -X -9 -@ ../camoucat/omni.ja)
    # The download manager's path adds each download to Firefox's list, which
    # otherwise opens the panel and writes the file into GTK's recent documents.
    substituteInPlace camoucat/camoucat.cfg \
      --replace-fail 'defaultPref("browser.download.panel.shown", true);' \
      'defaultPref("browser.download.panel.shown", true);
    defaultPref("browser.download.alwaysOpenPanel", false);
    defaultPref("browser.download.manager.addToRecentDocs", false);'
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
