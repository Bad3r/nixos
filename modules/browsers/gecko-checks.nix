{ lib, ... }:
{
  perSystem =
    { pkgs, ... }:
    let
      config.lib.stylix.colors.withHashtag = {
        base00 = "#0d1117";
        base05 = "#e6edf3";
        base06 = "#f0f6fc";
        base0D = "#4493f8";
      };
      gecko = import ./_gecko-mk-profile.nix {
        inherit pkgs lib config;
        osConfig = { };
      };
      inherit (import ./_gecko-extensions.nix { inherit pkgs lib config; })
        darkreaderPalette
        darkreaderStorageSeed
        ;
    in
    {
      checks."browsers/darkreader-palette-refresh" =
        pkgs.runCommand "darkreader-palette-refresh-check"
          {
            passthru.runtimeCheck = true;
            nativeBuildInputs = [
              pkgs.diffutils
              pkgs.jq
            ];
          }
          (
            ''
              storage_seed=${darkreaderStorageSeed}
              refresh=${lib.getExe gecko.darkreaderPaletteRefresh}
              palette=${darkreaderPalette}

            ''
            + builtins.readFile ../../tests/darkreader-palette-refresh/run.sh
          );
    };
}
