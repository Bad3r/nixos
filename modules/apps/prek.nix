/*
  Package: prek
  Description: Better `pre-commit`, re-engineered in Rust.
  Homepage: https://github.com/j178/prek
  Documentation: https://github.com/j178/prek#readme
  Repository: https://github.com/j178/prek

  Summary:
    * Manages and runs git hooks configured via pre-commit-config.yaml without a Python runtime.
    * Drop-in replacement for pre-commit with faster hook execution and workspace support.

  Options:
    install: Install git hook shims into the repository.
    run [--all-files]: Execute hooks against staged files or all tracked files.
    list: Show configured hooks in the active configuration.
    uninstall: Remove git hook shims from the repository.
*/
_:
let
  PrekModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.prek.extended;
    in
    {
      options.programs.prek.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable prek.";
        };

        package = lib.mkPackageOption pkgs "prek" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  flake.nixosModules.apps.prek = PrekModule;
}
