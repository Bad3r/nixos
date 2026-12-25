/*
  Package: typora
  Description: Minimalist Markdown editor with live inline preview.
  Homepage: https://typora.io/
  Documentation: https://support.typora.io/
  Repository: nil

  Notes:
    * Generates a VS Code Dark 2026 theme from the active Stylix palette and fonts.
    * Links the theme CSS into ~/.config/Typora/themes/ and merges the default theme keys into
      Typora's mutable hex-encoded profile.data at activation.
*/
{ config, ... }:
let
  vscode = config.flake.lib.vscodeDark2026.hex;
in
{
  flake.homeManagerModules.apps.typora =
    {
      config,
      osConfig,
      lib,
      pkgs,
      ...
    }:
    let
      nixosEnabled = lib.attrByPath [ "programs" "typora" "extended" "enable" ] false osConfig;
      stylixEnabled = config.stylix.enable or false;
      themeName = "vscode-dark-2026";
      themeFile = import ./_theme.nix {
        inherit
          config
          pkgs
          themeName
          vscode
          ;
      };
      managedSettings = (pkgs.formats.json { }).generate "typora-profile-settings.json" {
        theme = "${themeName}.css";
        backgroundColor = lib.toUpper config.lib.stylix.colors.withHashtag.base00;
        isDarkMode = config.stylix.polarity != "light";
      };
      # Typora rewrites profile.data (uuid, version, UI state), so merge the
      # managed theme keys at activation instead of linking the file.
      applySettings = pkgs.writeShellApplication {
        name = "typora-apply-settings";
        runtimeInputs = [ pkgs.python3 ];
        text = ''
          exec python3 -I ${./_apply-settings.py} "$1" ${managedSettings}
        '';
      };
    in
    {
      config = lib.mkIf (nixosEnabled && stylixEnabled) {
        xdg.configFile."Typora/themes/${themeName}.css".source = themeFile;
        home.activation.typora-settings = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          if ! run ${lib.getExe applySettings} ${lib.escapeShellArg "${config.xdg.configHome}/Typora"}; then
            warnEcho "typora: applying the managed theme failed; see the error above"
          fi
        '';
      };
    };
}
