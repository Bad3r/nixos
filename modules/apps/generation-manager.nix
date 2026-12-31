/*
  Package: generation-manager
  Description: Manage NixOS generations.
  Documentation: docs/architecture/06-reference.md
  Repository: https://github.com/Bad3r/nixos

  Summary:
    * Lists, cleans, rolls back, diffs, and inspects NixOS system generations.

  Options:
    list: List all system generations.
    clean [N]: Delete all but the current generation, the N-1 before it and any newer ones.
    switch <host>: Switch to a host configuration.
    rollback [N]: Roll back N generations.
    diff <g1> <g2>: Compare two generations.
    current: Show current generation information.
    gc: Delete store paths that no generation uses.
    info <gen>: Show detailed information about a generation.

  Notes:
    * Also runs as `nix run .#generation-manager -- ...`.
    * `diff` uses `nix-diff` when it is on PATH.
*/
_:
let
  mkGenerationManagerPackage =
    pkgs:
    pkgs.writeShellApplication {
      name = "generation-manager";
      runtimeInputs = with pkgs; [
        nix
        coreutils
        nixos-rebuild
        diffutils
        findutils
      ];
      text = builtins.readFile ./_generation-manager.sh;
    };

  GenerationManagerModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs."generation-manager".extended;
    in
    {
      options.programs."generation-manager".extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable generation-manager.";
        };

        package = lib.mkOption {
          type = lib.types.package;
          default = mkGenerationManagerPackage pkgs;
          defaultText = lib.literalExpression "pkgs.writeShellApplication { name = \"generation-manager\"; ... }";
          description = "Derivation providing the generation-manager wrapper.";
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  perSystem =
    { pkgs, ... }:
    {
      packages.generation-manager = mkGenerationManagerPackage pkgs;
    };

  flake.nixosModules.apps."generation-manager" = GenerationManagerModule;
}
