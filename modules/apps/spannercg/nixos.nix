/*
  Package: spannercg
  Description: Code intelligence and knowledge graph served from Google Cloud Spanner or local Spanner Omni.
  Homepage: https://github.com/cloudspannerecosystem/spannercg
  Documentation: https://github.com/cloudspannerecosystem/spannercg#readme
  Repository: https://github.com/cloudspannerecosystem/spannercg

  Summary:
    * Indexes repositories into a Spanner-backed code graph with call paths, source, and blast-radius queries.
    * Ships the native Rust codegraph-kernel extraction addon alongside the Node.js CLI and MCP server.

  Options:
    setup --backend omni: Configure local Spanner Omni (default localhost:15000).
    census / index / sync: Scope, index, and incrementally update a repository graph.
    serve --mcp: Run the stdio MCP server exposing spannercg_explore and spannercg_list_repos.
*/

_: {
  flake.nixosModules.apps.spannercg =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.spannercg.extended;
    in
    {
      options.programs.spannercg.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable spannercg.";
        };

        package = lib.mkPackageOption pkgs "spannercg" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
}
