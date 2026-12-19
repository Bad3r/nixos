/*
  Package: wine-tools
  Description: Bundle of Wine utilities including wine-staging, winetricks, and 32/64-bit Wine prefixes.
  Homepage: https://www.winehq.org/
  Documentation: https://wiki.winehq.org/Wine_User%27s_Guide
  Repository: https://gitlab.winehq.org/wine/wine

  Summary:
    * Runs Windows programs with 32-bit and 64-bit Wine staging, with winetricks for runtime components.

  Notes:
    * Proton runs through `umu-run` from the umu-launcher app module.
*/
_:
let
  WineToolsModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs."wine-tools".extended;
    in
    {
      options.programs."wine-tools".extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable Wine tools bundle (wine-staging, winetricks).";
        };

        package = lib.mkOption {
          type = lib.types.package;
          default = pkgs.wineWow64Packages.staging.override { embedInstallers = true; };
          description = "The Wine package to use, with the wine-mono and wine-gecko installers embedded.";
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [
          cfg.package
          pkgs.winetricks
        ];
      };
    };
in
{
  flake.nixosModules.apps."wine-tools" = WineToolsModule;
}
