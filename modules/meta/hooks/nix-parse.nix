_: {
  perSystem =
    { pkgs, ... }:
    {
      packages.hook-nix-parse = pkgs.writeShellApplication {
        name = "hook-nix-parse";
        runtimeInputs = [
          # Parse semantics must match what hosts run.
          pkgs.nixVersions.latest
          pkgs.coreutils
        ];
        text = # bash
          ''
            set -euo pipefail

            status=0
            if [ "$#" -eq 0 ]; then
              exit 0
            fi

            for path in "$@"; do
              if [ -f "$path" ]; then
                # Suppress parsed output, but keep parse errors on stderr.
                # pipe-operators is passed explicitly so the hook does not
                # depend on the invoking host's nix.conf feature list.
                nix-instantiate --extra-experimental-features pipe-operators \
                  --parse "$path" 1>/dev/null || status=$?
              fi
            done

            exit "$status"
          '';
      };
    };
}
