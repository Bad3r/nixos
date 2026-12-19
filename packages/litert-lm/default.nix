{
  lib,
  stdenv,
  python3Packages,
  fetchurl,
  autoPatchelfHook,
  unzip,
}:
let
  version = "0.21.0";
  # The NVIDIA SDK versions on its own; its setup.py pins the prebuilt libraries and NVIDIA's wheels.
  sdkVersion = "2.5.0";

  wheel =
    args:
    python3Packages.buildPythonPackage (
      {
        format = "wheel";
        src = fetchurl { inherit (args) url hash; };
        # Upstream ships no tests in its wheels.
        doCheck = false;
      }
      // removeAttrs args [
        "url"
        "hash"
      ]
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
      inherit version;
      url = "https://files.pythonhosted.org/packages/b8/47/c273b02d2f0bd97fc90707d18ed99918ade660f8d5d5a7a7142a25c6c223/litert_lm_api-${version}-py3-none-manylinux_2_27_x86_64.whl";
      hash = "sha256-q9F0GpI2AW9tQ9DuZKW8nkB1IYECGjFOqsSOKHllZwk=";
      pythonImportsCheck = [ "litert_lm" ];
    }
  );

  litert-lm-builder = wheel {
    pname = "litert-lm-builder";
    inherit version;
    url = "https://files.pythonhosted.org/packages/5e/5e/16fb5d71abb520dd0d269c213aaef50def46e89a4e91f848ec48c8184e0c/litert_lm_builder-${version}-py3-none-any.whl";
    hash = "sha256-FJY3SmBPzl/RR14PfyWBZU8Br/wx/WrlbGxbE2LUohQ=";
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
      version = "12.9.79";
      url = "https://files.pythonhosted.org/packages/bc/46/a92db19b8309581092a3add7e6fceb4c301a3fd233969856a8cbf042cd3c/nvidia_cuda_runtime_cu12-12.9.79-py3-none-manylinux2014_x86_64.manylinux_2_17_x86_64.whl";
      hash = "sha256-Jbui37AdSKm1nKR0oaxDxuv3AR8bC4zET1TrasSKlsM=";
      meta.license = lib.licenses.unfree;
    }
  );

  tensorrt-rtx-cu12-libs = wheel (
    native
    // {
      pname = "tensorrt-rtx-cu12-libs";
      version = "1.7.1.116";
      url = "https://files.pythonhosted.org/packages/1b/a3/6837578774740a487e1943066037ebffaf535cc04998004058648d1cbc72/tensorrt_rtx_cu12_libs-1.7.1.116-py3-none-manylinux_2_28_x86_64.whl";
      hash = "sha256-aMJhX+8VVudyEjVoL0YPPXirid8yCj80pBY2exRIF6g=";
      meta.license = lib.licenses.unfree;
    }
  );

  # setup.py downloads these two at build time; the archive also holds every other platform's.
  nvidiaPrebuilts = fetchurl {
    name = "litert-nvidia-prebuilts-${sdkVersion}";
    url = "https://storage.googleapis.com/litert/binaries/${sdkVersion}/litert_prebuilts.zip";
    hash = "sha256-7iBlkM9qBW9llHrmrBTfzKUabOm2UUI60r+7bBwP6LE=";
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
      src = fetchurl {
        url = "https://files.pythonhosted.org/packages/4d/cd/5a2ce343bca903cb628ba9296470176c3d81c6d8fc09758aee4765a78d0e/ai_edge_litert_sdk_nvidia-2.5.0.tar.gz";
        hash = "sha256-c9Rv17kjShUWMKkDIAWHreYHVfWa/yuWOeDlLd+Y/Q0=";
      };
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

  src = fetchurl {
    url = "https://files.pythonhosted.org/packages/4c/85/a1d8061f6937f2d398eb152c4fda01fd1b9f04129d3b46714ed385a3ef6e/litert_lm-${version}-py3-none-any.whl";
    hash = "sha256-h0hNsfCpdfv1ngq06XWAjH+TXnFJ65uqEm7/21RenVY=";
  };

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
