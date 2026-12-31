{
  lib,
  runCommandCC,
  ghidra,
  lief,
  lief-ghidra,
}:

let
  ghidraWithLief = ghidra.withExtensions (_: [ lief-ghidra ]);
in
runCommandCC "lief-ghidra-headless"
  {
    nativeBuildInputs = [ ghidraWithLief ];
  }
  ''
    lief_version=${lib.getVersion lief}
    fixture_source=${./test/fixture.c}
    smoke_test=${./test/LiefSmokeTest.java}

    export HOME="$TMPDIR/home"
    export XDG_CONFIG_HOME="$HOME/.config"
    export XDG_CACHE_HOME="$HOME/.cache"
    export LIEF_JNI_DEBUG=1
    mkdir -p "$HOME" projects scripts

    cc -O0 -fno-pie -no-pie "$fixture_source" -o fixture
    cp fixture fixture.saved
    chmod a-w fixture

    cp "$smoke_test" scripts/LiefSmokeTest.java

    if ! timeout 180 ghidra-analyzeHeadless "$PWD/projects" lief-smoke \
      -import "$PWD/fixture" -readOnly -noanalysis \
      -log "$PWD/application.log" \
      -scriptPath "$PWD/scripts" -postScript LiefSmokeTest.java "$lief_version" \
      > headless.log 2>&1; then
      cat headless.log
      exit 1
    fi
    cat headless.log
    grep -F "LIEF_GHIDRA_SMOKE_OK version=$lief_version" headless.log
    grep -F "'lief/Utils' registered" application.log
    cmp fixture fixture.saved

    mkdir -p "$out"
    cp headless.log application.log "$out/"
  ''
