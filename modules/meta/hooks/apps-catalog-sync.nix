_: {
  perSystem =
    { pkgs, ... }:
    {
      packages.hook-apps-catalog-sync = pkgs.writeShellApplication {
        name = "hook-apps-catalog-sync";
        runtimeInputs = [
          pkgs.git
          pkgs.coreutils
          pkgs.gnugrep
          pkgs.gnused
          pkgs.gawk
          pkgs.findutils
        ];
        text = builtins.readFile ./_apps-catalog-sync.sh;
      };
    };
}
