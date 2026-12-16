/*
  Package: camoucat
  Description: Firefox build that spoofs a consistent device fingerprint, driven through Playwright.
  Homepage: https://camoubrowser.com/
  Repository: https://github.com/daijro/camoucat

  Notes:
    * Uses the browser packaged in packages/camoucat.
    * Bundled Linux fonts include nonfree Adobe fonts.
*/
_:
let
  CamoucatModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.camoucat.extended;
    in
    {
      options.programs.camoucat.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable Camoucat.";
        };

        package = lib.mkPackageOption pkgs "camoucat" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  nixpkgs.allowedUnfreePackages = [ "camoucat" ];
  flake.nixosModules.browsers.camoucat = CamoucatModule;
}
