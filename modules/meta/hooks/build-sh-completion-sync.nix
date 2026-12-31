_: {
  perSystem =
    { pkgs, ... }:
    {
      packages.hook-build-sh-completion-sync = pkgs.writeShellApplication {
        name = "hook-build-sh-completion-sync";
        runtimeInputs = [
          pkgs.git
          pkgs.coreutils
          pkgs.gnugrep
          pkgs.gnused
        ];
        text = builtins.readFile ./_build-sh-completion-sync.sh;
      };
    };
}
