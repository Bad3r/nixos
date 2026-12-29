/*
  Package: scip-python
  Description: SCIP semantic code indexer for Python.
  Homepage: https://github.com/sourcegraph/scip-python
  Documentation: https://github.com/sourcegraph/scip-python#readme
  Repository: https://github.com/sourcegraph/scip-python

  Summary:
    * Generates SCIP protobuf indexes from Python repositories using Pyright's type analyzer.
    * Bundles typeshed stubs in a self-contained Node.js CLI with no runtime npm dependencies.

  Options:
    --project-name: Set the project name recorded in the SCIP index.
    --cwd: Select the Python project root directory to analyze.
    --environment: Pass a JSON package list to avoid invoking pip when no virtualenv is active.
    --output: Write the generated .scip index to the given path.
*/

_: {
  flake.nixosModules.apps.scip-python =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs."scip-python".extended;
    in
    {
      options.programs.scip-python.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable scip-python.";
        };

        package = lib.mkPackageOption pkgs "scip-python" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
}
