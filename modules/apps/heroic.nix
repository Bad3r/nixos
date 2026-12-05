/*
  Package: heroic
  Description: Game launcher for GOG, Epic Games, and Amazon Games.
  Homepage: https://heroicgameslauncher.com/
  Documentation: https://github.com/Heroic-Games-Launcher/HeroicGamesLauncher#readme
  Repository: https://github.com/Heroic-Games-Launcher/HeroicGamesLauncher
*/
{
  flake.nixosModules.apps.heroic =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.heroic.extended;
    in
    {
      options.programs.heroic.extended = {
        enable = lib.mkEnableOption "Heroic Games Launcher";
        package = lib.mkPackageOption pkgs "heroic" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
}
