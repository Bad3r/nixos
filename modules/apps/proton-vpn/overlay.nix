_:
let
  Overlay =
    { config, lib, ... }:
    let
      cfg = config.programs."proton-vpn".extended;
      trayIconName = "protonvpn-tray";
    in
    {
      config = lib.mkIf cfg.enable {
        nixpkgs.overlays = [
          (_final: prev: {
            # Crash reports and usage statistics default to on, and the app
            # saves only the settings the user changed.
            pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
              (_pyFinal: pyPrev: {
                proton-vpn-api-core = pyPrev.proton-vpn-api-core.overridePythonAttrs (old: {
                  postPatch = (old.postPatch or "") + ''
                    substituteInPlace proton/vpn/core/settings/settings.py \
                      --replace-fail 'DEFAULT_ANONYMOUS_CRASH_REPORTS = True' \
                                     'DEFAULT_ANONYMOUS_CRASH_REPORTS = False' \
                      --replace-fail 'DEFAULT_TELEMETRY = True' 'DEFAULT_TELEMETRY = False'
                  '';
                });
              })
            ];

            proton-vpn = prev.proton-vpn.overrideAttrs (old: {
              postPatch = (old.postPatch or "") + ''
                substituteInPlace proton/vpn/app/gtk/widgets/main/tray_icon.py \
                  --replace-fail 'TRAY_ICON_NAME = "proton-vpn-sign"' \
                                 'TRAY_ICON_NAME = "${trayIconName}"'

                substituteInPlace proton/vpn/app/gtk/widgets/main/tray_indicator.py \
                  --replace-fail 'ICONS_PATH / f"state-{states.Disconnected.__name__.lower()}.svg"' \
                                 '"${trayIconName}"' \
                  --replace-fail 'ICONS_PATH / f"state-{states.Connected.__name__.lower()}.svg"' \
                                 '"${trayIconName}"' \
                  --replace-fail 'ICONS_PATH / f"state-{states.Error.__name__.lower()}.svg"' \
                                 '"${trayIconName}"'
              '';
            });
          })
        ];
      };
    };
in
{
  flake.customOverlays."proton-vpn" = Overlay;
}
