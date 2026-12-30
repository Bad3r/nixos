{
  lib,
  buildNpmPackage,
  rustPlatform,
  fetchFromGitHub,
  makeWrapper,
  nodejs_24,
  stdenv,
}:

let
  pin = lib.importJSON ./hashes.json;
  baseVersion = lib.head (lib.splitString "-unstable-" pin.version);

  src = fetchFromGitHub {
    owner = "Bad3r";
    repo = "spannercg";
    inherit (pin) rev;
    hash = pin.srcHash;
  };

  kernel = rustPlatform.buildRustPackage {
    pname = "spannercg-codegraph-kernel";
    inherit (pin) version cargoHash;
    inherit src;
    sourceRoot = "${src.name}/codegraph-kernel";

    # cdylib N-API addon resolves napi_* symbols from Node at dlopen time;
    # contract and extraction verification run under Node in spannercg's installCheckPhase.
    doCheck = false;

    installPhase = ''
      runHook preInstall
      install -Dm755 \
        "target/${stdenv.hostPlatform.rust.rustcTargetSpec}/release/libcodegraph_kernel.so" \
        "$out/lib/codegraph-kernel.node"
      runHook postInstall
    '';
  };
in
buildNpmPackage rec {
  pname = "spannercg";
  inherit (pin) version npmDepsHash;
  inherit src;

  nodejs = nodejs_24;
  nativeBuildInputs = [ makeWrapper ];
  makeCacheWritable = true;

  postInstall = ''
    install -Dm755 "${kernel}/lib/codegraph-kernel.node" \
      "$out/lib/node_modules/@google-cloud/spannercg/kernel/codegraph-kernel.node"

    # Match upstream's launcher flags (src/extraction/wasm-runtime-flags.ts) so
    # Node skips the double-spawn re-exec and preserves process.ppid for MCP supervision.
    rm "$out/bin/spannercg"
    makeWrapper "${lib.getExe nodejs_24}" "$out/bin/spannercg" \
      --add-flags "--liftoff-only" \
      --add-flags "--disable-warning=ExperimentalWarning" \
      --add-flags "--disable-warning=MetadataLookupWarning" \
      --add-flags "$out/lib/node_modules/@google-cloud/spannercg/dist/bin/codegraph.js"
  '';

  doInstallCheck = true;

  # Compare against the upstream base version because versionCheckHook expects
  # the full `<base>-unstable-YYYY-MM-DD` suffix in `--version` output.
  installCheckPhase = ''
    runHook preInstallCheck
    export HOME="$TMPDIR"

    reported_version="$("$out/bin/spannercg" --version)"
    pkg_version="$("${lib.getExe nodejs_24}" -e '
      console.log(require(process.argv[1]).version);
    ' "$out/lib/node_modules/@google-cloud/spannercg/package.json")"

    if [ "$reported_version" != "$pkg_version" ] || [ "$reported_version" != "${baseVersion}" ]; then
      echo "spannercg version mismatch: --version=$reported_version package.json=$pkg_version expected=${baseVersion}" >&2
      exit 1
    fi

    SPANNERCG_KERNEL_DEBUG=1 "${lib.getExe nodejs_24}" -e '
      const loader = require(process.argv[1]);
      const kernel = loader.getKernel();
      if (!kernel) {
        throw new Error("codegraph-kernel.node failed to load or pass contract verification");
      }
      const info = kernel.contractInfo();
      if (!Array.isArray(info.languages) || info.languages.length === 0) {
        throw new Error("codegraph-kernel reported no supported languages");
      }
      const result = kernel.extractFile("check.ts", "export function greet() { return 1; }", "typescript");
      if (!result || !result.nodes || result.nodes.byteLength === 0) {
        throw new Error("codegraph-kernel extractFile returned no nodes");
      }
    ' "$out/lib/node_modules/@google-cloud/spannercg/dist/extraction/kernel/loader.js"

    runHook postInstallCheck
  '';

  passthru = {
    inherit kernel;
    updateScript = ./update.py;
  };

  meta = {
    description = "Code intelligence and knowledge graph served from Google Cloud Spanner or local Spanner Omni";
    homepage = "https://github.com/Bad3r/spannercg";
    changelog = "https://github.com/Bad3r/spannercg/commits/${pin.rev}";
    license = lib.licenses.mit;
    mainProgram = "spannercg";
    platforms = lib.platforms.linux;
  };
}
