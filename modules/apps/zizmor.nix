/*
  Package: zizmor
  Description: Static analysis for GitHub Actions.
  Homepage: https://docs.zizmor.sh/
  Documentation: https://docs.zizmor.sh/usage/
  Repository: https://github.com/zizmorcore/zizmor

  Summary:
    * Finds security problems in GitHub Actions workflows and composite actions, such as template injection, unpinned actions, and excessive permissions.
    * Checks pinned actions against GitHub for known vulnerabilities and impostor commits when it has a token.

  Options:
    --offline: Skip the audits that need the network.
    --gh-token: Set the GitHub API token for the online audits.
    --persona: Choose how strict the audits are (regular, pedantic, auditor).
    --fix: Apply the automatic fixes of the findings that have one.
    --format: Select the output format (plain, json, sarif, github).
*/
_:
let
  ZizmorModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.zizmor.extended;
    in
    {
      options.programs.zizmor.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable zizmor.";
        };

        package = lib.mkPackageOption pkgs "zizmor" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  flake.nixosModules.apps.zizmor = ZizmorModule;
}
