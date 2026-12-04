/*
  NH Integration (shared hosts)

  NH is host workflow infrastructure (deployment + cleanup), not a generic
  package-only app toggle. This module wires the native NixOS `programs.nh`
  options with owner-derived paths and thins system generations before each
  clean (see nh-thin-generations.sh).
*/
{
  lib,
  metaOwner,
  ...
}:
let
  body =
    { config, pkgs, ... }:
    let
      thinGenerations = pkgs.writeShellApplication {
        name = "nh-thin-generations";
        runtimeInputs = [
          pkgs.coreutils
          config.nix.package
        ];
        text = builtins.readFile ./nh-thin-generations.sh;
      };
      ownerHome = config.users.users.${metaOwner.username}.home;
      ownerFlakeDir = "${ownerHome}/nixos";
    in
    {
      programs.nh = {
        enable = lib.mkDefault true;
        flake = lib.mkDefault ownerFlakeDir;

        clean = {
          enable = lib.mkDefault true;
          dates = lib.mkDefault "daily";
          extraArgs = lib.mkDefault "--keep-since 14d --keep 3";
        };
      };

      # nh keeps by age and count only; thinning first leaves nothing for it
      # to delete from the system profile.
      systemd.services.nh-clean.preStart = lib.mkIf config.programs.nh.clean.enable (
        lib.getExe thinGenerations
      );
    };
in
{
  flake.nixosModules.hosts-common.imports = [ body ];
}
