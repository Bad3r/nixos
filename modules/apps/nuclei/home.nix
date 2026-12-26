/*
  Package: nuclei
  Description: Template-based vulnerability scanner focusing on configurability, extensibility, and ease of use.
  Homepage: https://github.com/projectdiscovery/nuclei
*/
_: {
  flake.homeManagerModules.apps.nuclei =
    {
      osConfig,
      lib,
      pkgs,
      ...
    }:
    let
      nixosEnabled = lib.attrByPath [ "programs" "nuclei" "extended" "enable" ] false osConfig;
    in
    {
      config = lib.mkIf nixosEnabled {
        # Keeps denial-of-service and similar templates out of default scans.
        # nuclei used to download this file with its update check.
        xdg.configFile."nuclei/.nuclei-ignore" = {
          source = pkgs.runCommand "nuclei-ignore" { } ''
            cp ${osConfig.programs.nuclei-templates.extended.package.src}/.nuclei-ignore "$out"
          '';
          force = true;
        };
      };
    };
}
