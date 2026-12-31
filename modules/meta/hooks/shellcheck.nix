/*
  Check: ShellCheck over every shell file in the tree.

  A commit runs the hook on staged files only. This check covers the whole tree
  in `nix flake check`, without the dev shell; check.yml also runs the hook on
  every file. The check runs the hook's own binary. SC1091 can still differ in
  the hook: ShellCheck follows a sourced file only when that file is also an
  argument, and prek passes staged files at a commit and batches otherwise.
*/
_: {
  perSystem =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      checks.shellcheck-tree =
        let
          shellSources = lib.fileset.toSource {
            root = ../../..;
            fileset = lib.fileset.unions [
              (lib.fileset.fileFilter (file: file.hasExt "sh") ../../..)
              # Git runs these by name, so they have no extension.
              ../../../scripts/hooks/git
            ];
          };
        in
        pkgs.runCommand "shellcheck-tree-check"
          {
            # Opts this check into the runtime build step in
            # .github/workflows/check.yml, which otherwise only forces drvPaths.
            passthru.runtimeCheck = true;
            nativeBuildInputs = [
              config.pre-commit.settings.hooks.shellcheck.package
              pkgs.findutils
            ];
          }
          ''
            set -o errexit -o nounset -o pipefail

            # find reports success when it matches nothing, so prove that the
            # same command fails on a finding (SC2086) before trusting the tree.
            lint() {
              find "$1" -type f -print0 | sort -z | xargs -0 shellcheck
            }

            mkdir planted
            printf '#!/usr/bin/env bash\necho $1\n' >planted/fixture.sh
            if lint planted >/dev/null; then
              echo "shellcheck-tree: no finding in the planted file, so the scan below would pass regardless" >&2
              exit 1
            fi

            cd ${shellSources}
            lint .
            echo "ShellCheck reported nothing across the tree" >"$out"
          '';
    };
}
