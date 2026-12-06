/*
  Package: remmina
  Description: GTK remote desktop client for managing saved connection profiles.
  Homepage: https://remmina.org/
  Documentation: https://remmina.gitlab.io/remminadoc.gitlab.io/
  Repository: https://gitlab.com/Remmina/Remmina

  Summary:
    * Provides a tabbed GTK client for RDP, VNC, SPICE, NX, X2Go, SSH, SFTP, and related remote-access workflows.
    * Supports reusable connection profiles, SSH tunneling, and plugin-driven protocol integration from one interface.

  Options:
    -c <file.remmina>: Connect using a saved profile file or a supported URI.
    --set-option key=value --update-profile <file.remmina>: Modify stored profile settings from the command line.
*/
_:
let
  RemminaModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.remmina.extended;
      vaapi = config.gpu.intel.vaapi;
      rdpMimeInfo = pkgs.writeTextDir "share/mime/packages/application-x-rdp.xml" ''
        <?xml version="1.0" encoding="UTF-8"?>
        <mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
          <mime-type type="application/x-rdp">
            <comment>RDP connection file</comment>
            <icon name="application-x-rdp"/>
            <glob-deleteall/>
            <glob pattern="*.rdp"/>
          </mime-type>
        </mime-info>
      '';
    in
    {
      options.programs.remmina.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable remmina.";
        };

        package = lib.mkPackageOption pkgs "remmina" { };

      };

      config = lib.mkIf cfg.enable (
        lib.mkMerge [
          {
            environment.systemPackages = [
              cfg.package
              rdpMimeInfo
            ];
          }
          # An overlay, so every launcher (safeguard-rdp, 1drdp) starts the
          # same wrapped Remmina.
          (lib.mkIf (vaapi.device != null) {
            nixpkgs.overlays = [
              (_: prev: {
                remmina = prev.remmina.overrideAttrs (old: {
                  preFixup = (old.preFixup or "") + ''
                    gappsWrapperArgs+=(
                      ${lib.escapeShellArgs (
                        lib.concatLists (
                          lib.mapAttrsToList (name: value: [
                            "--set"
                            name
                            value
                          ]) (vaapi.environment // { FREERDP_HWCTX_DEVICE = vaapi.device; })
                        )
                      )}
                    )
                  '';
                });
              })
            ];
          })
        ]
      );
    };
in
{
  flake.nixosModules.apps.remmina = RemminaModule;
}
