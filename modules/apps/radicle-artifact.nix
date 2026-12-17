/*
  Package: radicle-artifact
  Description: Content-addressed artifact releases and seeding for Radicle repositories.
  Homepage: https://radicle.network/nodes/radicle.norman.life/rad:z4VYyJ9KuwMNkXGQnmKuGPGKw3inv
  Repository: https://radicle.network/nodes/radicle.norman.life/rad:z4VYyJ9KuwMNkXGQnmKuGPGKw3inv

  Summary:
    * `rad-artifact` records artifacts in release COBs, and downloads, verifies, and seeds them.
    * `rad-artifact-node` is the seeding daemon that `rad-artifact node start` launches.
    * Radicle Desktop looks both binaries up to download and seed release artifacts.
*/
_:
let
  RadicleArtifactModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs."radicle-artifact".extended;
    in
    {
      options.programs."radicle-artifact".extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable the Radicle artifact tools.";
        };

        package = lib.mkPackageOption pkgs "radicle-artifact" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  flake.nixosModules.apps."radicle-artifact" = RadicleArtifactModule;
}
