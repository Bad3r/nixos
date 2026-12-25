/*
  Package: dnsleak
  Description: Check whether DNS lookups leave through a resolver other than Cloudflare WARP's.
  Homepage: https://github.com/Bad3r/nixos
  Documentation: docs/apps/cloudflare/warp/README.md
  Repository: https://github.com/Bad3r/nixos

  Summary:
    * Asks Akamai (`whoami.ipv4.akahelp.net`) which resolver queried it for this host.
    * Compares that address with Cloudflare's published ranges, WARP's state and systemd-resolved's routing.
    * Exits 0 for no leak seen, 2 for a leak, and 1 when it could not tell, as with WARP off.
*/
_:
let
  DnsleakModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.dnsleak.extended;
    in
    {
      options.programs.dnsleak.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable dnsleak.";
        };

        package = lib.mkPackageOption pkgs "dnsleak" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  flake.nixosModules.apps.dnsleak = DnsleakModule;

  perSystem =
    { pkgs, ... }:
    {
      packages.dnsleak = pkgs.callPackage ../../packages/dnsleak { };
    };
}
