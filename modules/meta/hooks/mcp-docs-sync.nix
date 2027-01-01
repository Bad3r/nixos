_: {
  perSystem =
    { pkgs, ... }:
    {
      packages.hook-mcp-docs-sync = pkgs.writeShellApplication {
        name = "hook-mcp-docs-sync";
        runtimeInputs = [
          pkgs.git
          # Eval semantics must match what hosts run.
          pkgs.nixVersions.latest
          pkgs.coreutils
          pkgs.diffutils
          pkgs.gnused
          pkgs.gnutar
        ];
        text = builtins.readFile ./_mcp-docs-sync.sh;
      };
    };
}
