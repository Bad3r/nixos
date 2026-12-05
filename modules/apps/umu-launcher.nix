/*
  Package: umu-launcher
  Description: Runs Windows games under Proton outside Steam with game-specific Protonfixes.
  Homepage: https://github.com/Open-Wine-Components/umu-launcher
  Documentation: https://github.com/Open-Wine-Components/umu-launcher#readme
  Repository: https://github.com/Open-Wine-Components/umu-launcher
*/
{
  flake.nixosModules.apps.umu-launcher =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.umu-launcher.extended;
    in
    {
      options.programs.umu-launcher.extended = {
        enable = lib.mkEnableOption "umu-launcher";
        package = lib.mkPackageOption pkgs "umu-launcher" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
}
