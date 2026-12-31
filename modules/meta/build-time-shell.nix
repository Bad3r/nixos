/*
  Check: build-time shell text avoids programmable-completion builtins.

  The bash a runCommand builder runs is built without programmable completion,
  so `compgen` is not a builtin there, it is an unresolved command. In a
  condition context that difference is silent rather than fatal: an assertion
  whose condition is a `compgen -G` call takes its else branch and reports a
  pass on every run while checking nothing. `declare -F`, `declare -p` and a
  `shopt -s nullglob` array are plain builtins and cover the same ground.

  Scoped to the trees whose shell text a Nix build or a writeShellApplication
  wrapper executes. scripts/ is included because several of its files are
  packaged through builtins.readFile and run under runtimeShell, which lacks the
  builtin as well.

  Matched at command positions only, so the prose in this file and in the
  comments that explain the rule are not themselves hits, and planted against a
  fixture before the tree is scanned: a detector that cannot report a hit is the
  same defect this guards against.
*/
{ lib, ... }:
{
  perSystem =
    { pkgs, ... }:
    let
      sources = lib.fileset.toSource {
        root = ../..;
        fileset = lib.fileset.unions [
          (lib.fileset.fileFilter (file: file.hasExt "nix" || file.hasExt "sh") ../../modules)
          (lib.fileset.fileFilter (file: file.hasExt "nix" || file.hasExt "sh") ../../packages)
          (lib.fileset.fileFilter (file: file.hasExt "sh") ../../scripts)
          (lib.fileset.fileFilter (file: file.hasExt "sh") ../../tests)
        ];
      };
    in
    {
      checks.build-time-shell =
        pkgs.runCommand "build-time-shell-check"
          {
            # Opts this check into the runtime build step in
            # .github/workflows/check.yml, which otherwise only forces drvPaths.
            passthru.runtimeCheck = true;
            nativeBuildInputs = [
              pkgs.gnugrep
              pkgs.coreutils
            ];
          }
          (
            ''
              sources=${sources}

            ''
            + builtins.readFile ../../tests/build-time-shell/run.sh
          );
    };
}
