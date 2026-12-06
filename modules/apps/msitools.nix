/*
  Package: msitools
  Description: Tools to inspect, extract, and build Windows Installer (.msi) files.
  Homepage: https://gitlab.gnome.org/GNOME/msitools
  Documentation: https://gitlab.gnome.org/GNOME/msitools
  Repository: https://gitlab.gnome.org/GNOME/msitools

  Summary:
    * Unpacks and inspects MSI packages without Windows.
    * Builds MSI files from WiX sources with wixl.

  Options:
    msiextract: Extracts the files inside an MSI package.
    msiinfo: Prints MSI tables, summary information, and streams.
    msibuild: Creates or modifies an MSI package.
    wixl: Builds an MSI from a WiX source file.
*/
{
  flake.nixosModules.apps.msitools =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.msitools.extended;
    in
    {
      options.programs.msitools.extended = {
        enable = lib.mkEnableOption "msitools";
        package = lib.mkPackageOption pkgs "msitools" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
}
