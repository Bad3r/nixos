{
  lib,
  stdenvNoCC,
  fetchurl,
  makeWrapper,
  nodejs_24,
  python3Packages,
  versionCheckHook,
}:

let
  pin = lib.importJSON ./hashes.json;
in
stdenvNoCC.mkDerivation {
  pname = "scip-python";
  inherit (pin) version;

  src = fetchurl {
    url = "https://registry.npmjs.org/@sourcegraph/scip-python/-/scip-python-${pin.version}.tgz";
    hash = pin.srcHash;
  };

  nativeBuildInputs = [ makeWrapper ];
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/lib/scip-python" "$out/bin"
    cp -r index.js dist package.json README.md "$out/lib/scip-python/"
    if [ -f LICENSE.txt ]; then cp LICENSE.txt "$out/lib/scip-python/"; fi
    makeWrapper "${lib.getExe nodejs_24}" "$out/bin/scip-python" \
      --add-flags "$out/lib/scip-python/index.js" \
      --suffix PATH : "${lib.makeBinPath [ python3Packages.pip ]}"
    runHook postInstall
  '';

  doInstallCheck = true;
  nativeInstallCheckInputs = [ versionCheckHook ];

  preInstallCheck = ''
    export HOME="$TMPDIR"
  '';

  postInstallCheck = ''
    mkdir -p "$TMPDIR/scip-check"
    cat > "$TMPDIR/scip-check/a.py" <<'EOF'
    def add(x: int, y: int) -> int:
        return x + y
    EOF
    cat > "$TMPDIR/scip-check/b.py" <<'EOF'
    from a import add

    result = add(1, 2)
    EOF
    "$out/bin/scip-python" index \
      --cwd "$TMPDIR/scip-check" \
      --project-name check \
      --project-version 0.0.1 \
      --output "$TMPDIR/check-default.scip"
    test -s "$TMPDIR/check-default.scip"
    grep -qa 'b\.py' "$TMPDIR/check-default.scip"
    grep -qa 'add' "$TMPDIR/check-default.scip"
    printf '[]\n' > "$TMPDIR/scip-check-env.json"
    "$out/bin/scip-python" index \
      --cwd "$TMPDIR/scip-check" \
      --project-name check \
      --project-version 0.0.1 \
      --environment "$TMPDIR/scip-check-env.json" \
      --output "$TMPDIR/check.scip"
    test -s "$TMPDIR/check.scip"
    grep -qa 'b\.py' "$TMPDIR/check.scip"
    grep -qa 'add' "$TMPDIR/check.scip"
  '';

  passthru.updateScript = ./update.py;

  meta = {
    description = "SCIP semantic code indexer for Python";
    homepage = "https://github.com/sourcegraph/scip-python";
    changelog = "https://github.com/sourcegraph/scip-python/releases/tag/v${pin.version}";
    license = lib.licenses.mit;
    mainProgram = "scip-python";
    platforms = lib.platforms.linux;
  };
}
