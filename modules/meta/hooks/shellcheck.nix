/*
  Check: ShellCheck over every shell file in the tree.

  The pre-commit hook only sees staged files and does not run in CI, so a
  finding in a file nobody stages again could stay on main. The check runs the
  hook's own binary. SC1091 can still differ: ShellCheck follows a sourced file
  only when that file is also an argument, and the hook passes staged files.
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
