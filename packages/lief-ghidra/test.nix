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
  (
    ''
      lief_version=${lib.getVersion lief}
      fixture_source=${./test/fixture.c}
      smoke_test=${./test/LiefSmokeTest.java}

    ''
    + builtins.readFile ./test/run.sh
  )
