# camoucat, the launcher paired with the browser build, on the camoucore it pins, with fpgen and its pinned model, never downloading.
{
  lib,
  buildPythonPackage,
  fetchPypi,
  fetchurl,
  unzip,
  hatchling,
  jq,
  poetry-core,
  pythonRelaxDepsHook,
  setuptools,
  camoucat,
  pin,
  python,
  click,
  httpx,
  indexed-zstd,
  inquirer,
  language-tags,
  numpy,
  orjson,
  platformdirs,
  playwright,
  pysocks,
  pyyaml,
  requests,
  rich,
  rich-click,
  screeninfo,
  typing-extensions,
  ua-parser,
  zstandard,
}:

let
  model = fetchurl {
    url = pin.modelUrl;
    hash = pin.modelHash;
  };

  fpgen = buildPythonPackage {
    pname = "fpgen";
    version = pin.fpgenVersion;
    pyproject = true;

    src = fetchPypi {
      pname = "fpgen";
      version = pin.fpgenVersion;
      hash = pin.fpgenHash;
    };

    build-system = [ poetry-core ];
    nativeBuildInputs = [ unzip ];
    dependencies = [
      click
      httpx
      indexed-zstd
      numpy
      orjson
      zstandard
    ];

    # The model is the store's: fpgen never refreshes it on import.
    postPatch = ''
      substituteInPlace fpgen/pkgman.py \
        --replace-fail "files_are_recent(FILE_PAIRS.values())" "True"
    '';

    postInstall = ''
      unzip -q ${model} -d $out/${python.sitePackages}/fpgen/data
    '';

    pythonImportsCheck = [ "fpgen" ];

    meta = {
      description = "Browser fingerprint generator from a Bayesian network of real traffic";
      homepage = "https://github.com/scrapfly/fingerprint-generator";
      license = lib.licenses.asl20;
    };
  };

  cursory = buildPythonPackage {
    pname = "cursory";
    version = pin.cursoryVersion;
    pyproject = true;

    src = fetchPypi {
      pname = "cursory";
      version = pin.cursoryVersion;
      hash = pin.cursoryHash;
    };

    build-system = [ setuptools ];
    dependencies = [ numpy ];

    pythonImportsCheck = [ "cursory" ];

    meta = {
      description = "Human-like mouse trajectories with timings";
      homepage = "https://github.com/Vinyzu/cursory";
      license = lib.licenses.lgpl3Plus;
    };
  };

  myuri = buildPythonPackage {
    pname = "myuri";
    version = pin.myuriVersion;
    pyproject = true;

    src = fetchPypi {
      pname = "myuri";
      version = pin.myuriVersion;
      hash = pin.myuriHash;
    };

    build-system = [ hatchling ];
    dependencies = [ cursory ];

    pythonImportsCheck = [ "myuri" ];

    meta = {
      description = "Human-like cursor, keyboard and scroll input for browser drivers";
      homepage = "https://github.com/JWriter20/Myuri";
      license = lib.licenses.lgpl3Plus;
    };
  };

  camoucore = buildPythonPackage {
    pname = "camoucore";
    version = pin.coreVersion;
    pyproject = true;

    src = fetchPypi {
      pname = "camoucore";
      version = pin.coreVersion;
      hash = pin.coreHash;
    };

    build-system = [ setuptools ];
    nativeBuildInputs = [
      jq
      pythonRelaxDepsHook
    ];
    # camoucore caps Playwright below the release nixpkgs ships; browser-fetch's
    # GuardTest launches this browser through the pair in its check.
    pythonRelaxDeps = [ "playwright" ];

    dependencies = [
      fpgen
      inquirer
      language-tags
      myuri
      numpy
      platformdirs
      playwright
      pysocks
      pyyaml
      requests
      rich
      rich-click
      screeninfo
      typing-extensions
      ua-parser
    ];

    # The model is the store's and read-only: check it against the pin, never fetch or re-date it.
    # Anti-bot telemetry, on upstream, posts to api.camoufox.com from every launch; it is off.
    postPatch = ''
      substituteInPlace core/src/fpgen_model.py \
        --replace-fail "            _stamp(data_dir)" "            pass" \
        --replace-fail "    print(f\"Downloading fpgen model {PIN['tag']}: {PIN['url']}\", file=sys.stderr)" \
                       "    raise FpgenModelError(f\"fpgen's model in {data_dir} is not the pinned {PIN['tag']}\")"
      for defaults in */src/*.defaults.json; do
        jq -e '.telemetry.default == true' "$defaults" >/dev/null
        jq --indent 1 '.telemetry.default = false' "$defaults" >"$defaults.new"
        mv "$defaults.new" "$defaults"
      done
    '';

    pythonImportsCheck = [
      "camoucore.camoucat.utils"
      "camoucore.fpgen_model"
    ];

    # The launcher's model pin and the one fpgen carries must agree, or the
    # first fingerprint fails at run time.
    postInstallCheck = ''
      ${python.interpreter} -c '
      from camoucore.camoucat.defaults import DEFAULTS_FILE
      from camoucore.fpgen_model import is_pinned
      import json
      assert is_pinned()
      assert json.loads(DEFAULTS_FILE.read_text())["telemetry"]["default"] is False
      '
    '';

    meta = {
      description = "Camoucat's launcher and the core it shares with Camouwolf";
      homepage = "https://github.com/CamouBrowser/camoucore";
      license = lib.licenses.mit;
    };
  };

in
buildPythonPackage {
  pname = "camoucat";
  version = pin.libraryVersion;
  pyproject = true;

  src = fetchPypi {
    pname = "camoucat";
    version = pin.libraryVersion;
    hash = pin.libraryHash;
  };

  build-system = [ poetry-core ];
  dependencies = [ camoucore ];

  # The launcher prefers this package's browser pin; it must name the packaged browser.
  postPatch = ''
    grep -q '"tag": "v${camoucat.version}"' camoucat_pin/browser-pin.json
  '';

  pythonImportsCheck = [
    "camoucat"
    "camoucat_pin"
  ];

  passthru = {
    inherit
      camoucore
      cursory
      fpgen
      model
      myuri
      ;
  };

  meta = {
    description = "Python launcher for the Camoucat browser";
    homepage = "https://github.com/daijro/camoucat";
    license = lib.licenses.mit;
  };
}
