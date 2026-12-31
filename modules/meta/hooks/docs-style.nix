_: {
  perSystem =
    { pkgs, ... }:
    {
      packages.hook-docs-style = pkgs.writeShellApplication {
        name = "hook-docs-style";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gnugrep
          pkgs.gawk
          pkgs.git
        ];
        text = builtins.readFile ./_docs-style.sh;
      };
    };
}
