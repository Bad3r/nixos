# camoucat, the launcher paired with the browser build, on the camoucore, browserforge and myuri it pins.
{
  lib,
  buildPythonPackage,
  fetchPypi,
  hatchling,
  jq,
  poetry-core,
  pythonRelaxDepsHook,
  setuptools,
  camoucat,
  pin,
  python,
  inquirer,
  language-tags,
  numpy,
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
}:

let
  browserforge = buildPythonPackage {
    pname = "browserforge";
    version = pin.browserforgeVersion;
    pyproject = true;

    src = fetchPypi {
      pname = "browserforge";
      version = pin.browserforgeVersion;
      hash = pin.browserforgeHash;
    };

    build-system = [ hatchling ];

    pythonImportsCheck = [ "browserforge" ];

    meta = {
      description = "Browser fingerprint and header generator with its model bundled";
      homepage = "https://github.com/daijro/browserforge";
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
      browserforge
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

    # Anti-bot telemetry, on upstream, posts to api.camoubrowser.com from every launch; it is off.
    postPatch = ''
      for defaults in */src/*.defaults.json; do
        jq -e '.telemetry.default == true' "$defaults" >/dev/null
        jq --indent 1 '.telemetry.default = false' "$defaults" >"$defaults.new"
        mv "$defaults.new" "$defaults"
      done
    '';

    pythonImportsCheck = [
      "camoucore.camoucat.utils"
      "camoucore.browserforge_model"
    ];

    # Drawing an identity loads browserforge's bundled model.
    postInstallCheck = ''
      ${python.interpreter} -c '
      from camoucore.camoucat.defaults import DEFAULTS_FILE
      from camoucore.camoucat.fingerprints import generate_fingerprint
      import json
      assert "Linux" in generate_fingerprint(os="linux")["navigator"]["userAgent"]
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
      browserforge
      camoucore
      cursory
      myuri
      ;
  };

  meta = {
    description = "Python launcher for the Camoucat browser";
    homepage = "https://github.com/daijro/camoucat";
    license = lib.licenses.mit;
  };
}
