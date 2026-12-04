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
      keep = 3;
      thinGenerations = pkgs.writeShellApplication {
        name = "nh-thin-generations";
        runtimeInputs = [
          pkgs.coreutils
          config.nix.package
        ];
        text = ''
          readonly default_floor=${toString keep}
        ''
        + builtins.readFile ./nh-thin-generations.sh;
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
          extraArgs = lib.mkDefault "--keep-since 14d --keep ${toString keep}";
        };
      };

      system.build.nh-thin-generations = thinGenerations;
      environment.systemPackages = lib.optionals config.programs.nh.clean.enable [ thinGenerations ];
      systemd.services = lib.mkIf config.programs.nh.clean.enable {
        nh-clean.preStart = lib.getExe thinGenerations;
      };
    };
in
{
  flake.nixosModules.hosts-common.imports = [ body ];
}
