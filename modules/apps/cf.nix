/*
  Package: cf
  Description: Cloudflare CLI covering the public Cloudflare API and Workers projects.
  Homepage: https://developers.cloudflare.com/cf/
  Documentation: https://developers.cloudflare.com/cf/get-started/
  Repository: https://github.com/cloudflare/cf

  Summary:
    * Generates 2,900+ commands from the Cloudflare API schema for zones, DNS, D1, KV, R2, and other products.
    * Builds, develops, and deploys Workers from a typed `cloudflare.config.ts`; `cf migrate` converts Wrangler projects.

  Options:
    cf cli search "<task>": Find a command from a plain-language task without credentials.
    cf schema <command>: Show the API request shape of a generated command.
    --dry-run: Print a request as JSON without sending it.
*/
_:
let
  CfModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.cf.extended;
    in
    {
      options.programs.cf.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable cf.";
        };

        package = lib.mkPackageOption pkgs "cf" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];

        environment.sessionVariables.CF_SEND_TELEMETRY = "false";
      };
    };
in
{
  flake.nixosModules.apps.cf = CfModule;
}
