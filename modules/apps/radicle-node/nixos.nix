/*
  Package: radicle-node
  Description: Radicle node and `rad` CLI for peer-to-peer code collaboration on Git.
  Homepage: https://radicle.dev/
  Documentation: https://radicle.dev/guides
  Repository: https://radicle.network/nodes/seed.radicle.dev/rad:z3gqcJUoA1n9HaHKufZs5FCSGazv5

  Summary:
    * `rad` creates identities, publishes repositories, and manages issues and patches stored in Git.
    * `git-remote-rad` makes `git push rad` and `git fetch rad` work against the local node.
    * `radicle-node` runs as a user service and syncs published repositories with seed nodes.

  Options:
    rad auth: Create the node identity under ~/.radicle/keys (once per user).
    rad init: Publish the current Git repository to the network.
    rad sync --announce: Announce local refs so seed nodes fetch them.
*/
_:
let
  RadicleNodeModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs."radicle-node".extended;
    in
    {
      options.programs."radicle-node".extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable the Radicle node and CLI.";
        };

        package = lib.mkPackageOption pkgs "radicle-node" { };
      };

      config = lib.mkIf cfg.enable {
        # Every Radicle release has unencrypted, unauthenticated node transport; private repos stay off the network.
        # https://radicle.dev/2026/09/23/disclosure-of-vulnerability-in-network-protocol
        nixpkgs.config.permittedInsecurePackages = [
          "radicle-node-1.11.0"
          "radicle-node-1.12.0"
        ];

        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  flake.nixosModules.apps."radicle-node" = RadicleNodeModule;
}
