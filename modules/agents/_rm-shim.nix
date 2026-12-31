# Shared rm shim: the codex, claude-code, and antigravity-cli wrappers route bare
# `rm` through rip so deletions stay recoverable. Only rm's own flags pass;
# rip's other modes (--empty-trash, --unbury, --graveyard, ...) stay out of reach.
# It refuses the folders in `keep` and every folder above them.
{
  lib,
  pkgs,
  keep ? [ ],
}:
let
  rip = pkgs.callPackage ../../packages/rip { };
in
pkgs.writeShellScriptBin "rm" (
  ''
    set -euo pipefail

    rip=${lib.getExe' rip "rip"}
    realpath=${lib.getExe' pkgs.coreutils "realpath"}
    keep=(${lib.escapeShellArgs keep})

  ''
  + builtins.readFile ./_rm-shim.sh
)
