{
  lib,
  buildNpmPackage,
  rustPlatform,
  fetchFromGitHub,
  makeWrapper,
  nodejs_24,
  stdenv,
  versionCheckHook,
}:

let
  pin = lib.importJSON ./hashes.json;

  src = fetchFromGitHub {
    owner = "cloudspannerecosystem";
    repo = "spannercg";
    tag = "v${pin.version}";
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

    # Upstream 0.1.19's SPANNERCG_* rename dropped `std::` on fallback
    # `env::var("CODEGRAPH_*")` calls across 13 extractors.
    postPatch = ''
      find src -name '*.rs' -exec sed -i 's/\.or_else(|_| env::var(/.or_else(|_| std::env::var(/g' {} +
    '';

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
  nativeInstallCheckInputs = [ versionCheckHook ];

  preInstallCheck = ''
    export HOME="$TMPDIR"
  '';

  postInstallCheck = ''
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
  '';

  passthru = {
    inherit kernel;
    updateScript = ./update.py;
  };

  meta = {
    description = "Code intelligence and knowledge graph served from Google Cloud Spanner or local Spanner Omni";
    homepage = "https://github.com/cloudspannerecosystem/spannercg";
    changelog = "https://github.com/cloudspannerecosystem/spannercg/releases/tag/v${pin.version}";
    license = lib.licenses.mit;
    mainProgram = "spannercg";
    platforms = lib.platforms.linux;
  };
}
