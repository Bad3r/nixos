/*
  Package: xwin
  Description: Downloads and unpacks the Microsoft CRT and Windows SDK for cross compilation.
  Homepage: https://github.com/Jake-Shadle/xwin
  Documentation: https://github.com/Jake-Shadle/xwin#readme
  Repository: https://github.com/Jake-Shadle/xwin

  Summary:
    * Fetches the headers and import libraries that clang and lld-link need to target MSVC.
    * Accepting the download requires agreeing to Microsoft licence terms.

  Options:
    splat: Unpack the downloaded SDK into a directory layout usable by clang-cl.
    download: Fetch the CRT and SDK packages without unpacking.
*/
{
  flake.nixosModules.apps.xwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.xwin.extended;
    in
    {
      options.programs.xwin.extended = {
        enable = lib.mkEnableOption "xwin";
        package = lib.mkPackageOption pkgs "xwin" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
}
