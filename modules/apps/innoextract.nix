/*
  Package: innoextract
  Description: Lists and extracts files from Inno Setup installers.
  Homepage: https://constexpr.org/innoextract/
  Documentation: https://github.com/dscharrer/innoextract#readme
  Repository: https://github.com/dscharrer/innoextract
*/
{
  flake.nixosModules.apps.innoextract =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.innoextract.extended;
    in
    {
      options.programs.innoextract.extended = {
        enable = lib.mkEnableOption "innoextract";
        package = lib.mkPackageOption pkgs "innoextract" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
}
