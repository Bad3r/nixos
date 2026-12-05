/*
  Package: protontricks
  Description: Finds Steam prefixes and runs Winetricks or Windows executables inside them.
  Homepage: https://github.com/Matoking/protontricks
  Documentation: https://github.com/Matoking/protontricks#readme
  Repository: https://github.com/Matoking/protontricks
*/
{
  flake.nixosModules.apps.protontricks =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.protontricks.extended;
    in
    {
      options.programs.protontricks.extended = {
        enable = lib.mkEnableOption "Protontricks";
        package = lib.mkPackageOption pkgs "protontricks" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
}
