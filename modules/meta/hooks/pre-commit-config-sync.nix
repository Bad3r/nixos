_: {
  perSystem =
    { pkgs, ... }:
    {
      packages.hook-pre-commit-config-sync = pkgs.writeShellApplication {
        name = "hook-pre-commit-config-sync";
        runtimeInputs = [
          pkgs.git
          # Eval semantics must match what hosts run.
          pkgs.nixVersions.latest
          pkgs.coreutils
          pkgs.gnugrep
        ];
        text = builtins.readFile ./_pre-commit-config-sync.sh;
      };
    };
}
