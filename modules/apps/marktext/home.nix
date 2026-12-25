/*
  Package: marktext
  Description: Electron-based Markdown editor with real-time preview and GitHub-flavored Markdown support.
  Homepage: https://marktext.app/
  Documentation: https://github.com/marktext/marktext#readme
  Repository: https://github.com/marktext/marktext

  Notes:
    * Generates VS Code Dark 2026 customCss from the active Stylix palette and fonts,
      matching Typora's editor width, sidebar styling, typography, and element styling.
    * Uses titleBarStyle = "custom" with the breadcrumb bar, window buttons, and titlebar
      spacer hidden so only the top-left menu button remains; word count moves to bottom right.
    * Merges the managed theme, font, and layout keys into ~/.config/marktext/preferences.json
      at activation instead of symlinking the mutable file.
    * MarkText 0.24.0 keeps Files (.side-bar) and Table Of Contents (.document-outline) as
      separate panes rather than tabs, and its Preferences window does not call addCustomStyle
      (so that window keeps the built-in dark colors and close button).
*/
{ config, ... }:
let
  vscode = config.flake.lib.vscodeDark2026.hex;
in
{
  flake.homeManagerModules.apps.marktext =
    {
      config,
      osConfig,
      lib,
      pkgs,
      ...
    }:
    let
      nixosEnabled = lib.attrByPath [ "programs" "marktext" "extended" "enable" ] false osConfig;
      stylixEnabled = config.stylix.enable or false;
      isLight = config.stylix.polarity == "light";
      inherit (config.stylix) fonts;

      customCss = import ./_theme.nix {
        inherit config vscode;
      };

      managedSettings = (pkgs.formats.json { }).generate "marktext-preferences.json" {
        theme = if isLight then "light" else "dark";
        followSystemTheme = false;
        darkModeTheme = "dark";
        lightModeTheme = "light";
        titleBarStyle = "custom";
        openedFilesInSidebar = false;
        wordWrapInToc = true;
        editorFontFamily = fonts.sansSerif.name;
        codeFontFamily = fonts.monospace.name;
        fontSize = 16;
        lineHeight = 1.6;
        codeFontSize = 14;
        editorLineWidth = "";
        inherit customCss;
      };

      # MarkText updates preferences.json atomically (mode 0600) when settings
      # change, so merge managed keys at activation instead of symlinking.
      applySettings = pkgs.writeShellApplication {
        name = "marktext-apply-settings";
        runtimeInputs = [ pkgs.python3 ];
        text = ''
          exec python3 -I ${./_apply-settings.py} "$1" ${managedSettings}
        '';
      };
    in
    {
      config = lib.mkIf (nixosEnabled && stylixEnabled) {
        home.activation.marktext-settings = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          if ! run ${lib.getExe applySettings} ${lib.escapeShellArg "${config.xdg.configHome}/marktext"}; then
            warnEcho "marktext: applying the managed theme failed; see the error above"
          fi
        '';
      };
    };
}
