{
  lib,
  stdenv,
  python3Packages,
  fetchurl,
  autoPatchelfHook,
  unzip,
}:
let
  pins = lib.importJSON ./hashes.json;
  inherit (pins.litert-lm) version;
  # The NVIDIA SDK versions on its own; its setup.py pins the prebuilt libraries and NVIDIA's wheels.
  sdkVersion = pins.ai-edge-litert-sdk-nvidia.version;

  source = pname: fetchurl { inherit (pins.${pname}) url hash; };

  wheel =
    args:
    python3Packages.buildPythonPackage (
      {
        inherit (pins.${args.pname}) version;
        format = "wheel";
        src = source args.pname;
        # Upstream ships no tests in its wheels.
        doCheck = false;
      }
      // args
    );

  native = {
    nativeBuildInputs = [ autoPatchelfHook ];
    buildInputs = [ stdenv.cc.cc.lib ];
    dontStrip = true;
  };

  litert-lm-api = wheel (
    native
    // {
      pname = "litert-lm-api";
      pythonImportsCheck = [ "litert_lm" ];
    }
  );

  litert-lm-builder = wheel {
    pname = "litert-lm-builder";
    dependencies = with python3Packages; [
      absl-py
      flatbuffers
      numpy
      protobuf
    ];
  };

  nvidia-cuda-runtime-cu12 = wheel (
    native
    // {
      pname = "nvidia-cuda-runtime-cu12";
      meta.license = lib.licenses.unfree;
    }
  );

  tensorrt-rtx-cu12-libs = wheel (
    native
    // {
      pname = "tensorrt-rtx-cu12-libs";
      meta.license = lib.licenses.unfree;
    }
  );

  # setup.py downloads these two at build time; the archive also holds every other platform's.
  nvidiaPrebuilts = fetchurl {
    name = "litert-nvidia-prebuilts-${sdkVersion}";
    url = "https://storage.googleapis.com/litert/binaries/${sdkVersion}/litert_prebuilts.zip";
    hash = pins.nvidiaPrebuiltsHash;
    recursiveHash = true;
    downloadToTemp = true;
    nativeBuildInputs = [ unzip ];
    postFetch = ''
      mkdir -p "$out"
      unzip -j "$downloadedFile" \
        linux_x86_64/libLiteRtCompilerPlugin_Nvidia.so \
        linux_x86_64/libLiteRtDispatch_Nvidia.so \
        -d "$out"
    '';
  };

  ai-edge-litert-sdk-nvidia = python3Packages.buildPythonPackage (
    native
    // {
      pname = "ai-edge-litert-sdk-nvidia";
      version = sdkVersion;
      pyproject = true;
      src = source "ai-edge-litert-sdk-nvidia";
      build-system = [ python3Packages.setuptools ];
      dependencies = [
        nvidia-cuda-runtime-cu12
        tensorrt-rtx-cu12-libs
      ];
      buildInputs = native.buildInputs ++ [
        nvidia-cuda-runtime-cu12
        tensorrt-rtx-cu12-libs
      ];
      env.LITERT_PREBUILTS_OPTIONAL = "1";
      postInstall = ''
        install -Dm755 -t "$out/${python3Packages.python.sitePackages}/ai_edge_litert_sdk_nvidia/vendors/nvidia" ${nvidiaPrebuilts}/*.so
      '';
      # The loader finds these through the Python packages above, not the library path.
      autoPatchelfIgnoreMissingDeps = [
        "libtensorrt_rtx.so.1"
        "libcudart.so.12"
      ];
      doCheck = false;
    }
  );
in
python3Packages.buildPythonApplication {
  pname = "litert-lm";
  inherit version;
  format = "wheel";

  src = source "litert-lm";

  dependencies = [
    ai-edge-litert-sdk-nvidia
    litert-lm-api
    litert-lm-builder
  ]
  ++ (with python3Packages; [
    click
    prompt-toolkit
    questionary
    typing-extensions
  ]);

  # Python opens the driver's libcuda.so.1 by name.
  makeWrapperArgs = [
    "--prefix"
    "LD_LIBRARY_PATH"
    ":"
    "/run/opengl-driver/lib"
  ];

  doCheck = false;

  passthru = {
    inherit nvidiaPrebuilts;
    updateScript = ./update.py;
  };

  meta = {
    description = "Runs and serves .litertlm language models on NVIDIA TensorRT-RTX, WebGPU, and CPU";
    homepage = "https://ai.google.dev/edge/litert-lm/overview";
    downloadPage = "https://github.com/google-ai-edge/LiteRT-LM";
    license = lib.licenses.asl20;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    mainProgram = "litert-lm";
    platforms = [ "x86_64-linux" ];
  };
}
