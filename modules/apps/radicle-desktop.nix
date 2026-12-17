/*
  Package: radicle-desktop
  Description: Desktop client for Radicle repositories, issues, and patches.
  Homepage: https://radicle.dev/
  Documentation: https://radicle.dev/guides
  Repository: https://radicle.network/nodes/seed.radicle.dev/rad:z4V1sjrXqjvFdnCUbxPFqd5p4DtH5

  Summary:
    * Browses repositories seeded by the local Radicle node.
    * Reviews, comments on, and merges patches, and triages issues, through the node's control socket.
    * Downloads and seeds release artifacts through the radicle-artifact tools.
*/
_:
let
  RadicleDesktopModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs."radicle-desktop".extended;
    in
    {
      options.programs."radicle-desktop".extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable the Radicle desktop app.";
        };

        package = lib.mkPackageOption pkgs "radicle-desktop" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];

        programs."radicle-artifact".extended.enable = lib.mkOverride 1050 true;
        programs."radicle-node".extended.enable = lib.mkOverride 1050 true;
      };
    };
in
{
  flake.nixosModules.apps."radicle-desktop" = RadicleDesktopModule;
}
