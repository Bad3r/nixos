/*
  Package: herdr-app
  Description: Herdr desktop app for terminals and coding agents.
  Homepage: https://github.com/herdrdev/herdr-app
  Documentation: https://github.com/herdrdev/herdr-app/tree/main/docs
  Repository: https://github.com/herdrdev/herdr-app

  Notes:
    * Home Manager links a VS Code Dark 2026 theme and merges it and the Stylix fonts into settings.json.
*/
{ config, inputs, ... }:
let
  inherit (config.flake.lib) vscodeDark2026;
  vscode = vscodeDark2026.hex;
  vscodeAlpha = vscodeDark2026.alpha;
  vscodeAnsi = vscodeDark2026.ansi;
in
{
  flake.nixosModules.apps.herdr-app =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.herdr-app.extended;
    in
    {
      options.programs.herdr-app.extended = {
        enable = lib.mkEnableOption "the Herdr desktop app";
        package = lib.mkOption {
          type = lib.types.package;
          default = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.herdr-app;
          defaultText = lib.literalExpression "inputs.llm-agents.packages.\${system}.herdr-app";
          description = "The Herdr desktop app package to use.";
        };
      };
      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };

  flake.homeManagerModules.apps.herdr-app =
    {
      config,
      osConfig,
      lib,
      pkgs,
      ...
    }:
    let
      colors = config.lib.stylix.colors.withHashtag;
      themeName = "vscode-dark-2026";
      dim = vscode."editorLineNumber.foreground";
      # VS Code Dark 2026 (2026-dark.json) over every herdr-app theme token.
      theme = {
        background = colors.base00; # editor.background
        foreground = colors.base05; # editor.foreground
        selection = vscode."editor.selectionBackground";
        cursor = colors.base05; # editorCursor.foreground
        colors = {
          inherit (vscode) foreground;
          surface = colors.base00; # editor.background
          chrome = colors.base01; # sideBar.background
          canvas = colors.base01; # panel.background
          popover = vscode."editorWidget.background";
          raised = vscode."checkbox.background";
          hover = vscodeAlpha."list.hoverBackground";
          selected = vscodeAlpha."list.activeSelectionBackground";
          border = colors.base02; # widget.border
          input = vscode."input.border";
          muted = colors.base04; # descriptionForeground
          inherit dim;
          accent = vscode."statusBarItem.prominentBackground";
          accent_foreground = vscode."button.foreground";
          solid = vscode."button.background";
          solid_foreground = vscode."button.foreground";
          ring = vscodeAlpha.focusBorder;
          working = vscode."list.warningForeground";
          blocked = vscode.errorForeground;
          done = vscode."charts.blue";
          idle = dim;
          unknown = dim;
        };
      };
      # VS Code Dark 2026 terminal ANSI defaults shared with Kitty.
      themeFile = (pkgs.formats.json { }).generate "herdr-app-${themeName}.json" (
        theme // { ansi = vscodeAnsi; }
      );
      managedSettings = (pkgs.formats.json { }).generate "herdr-app-settings.json" {
        theme = themeName;
        appearance = if config.stylix.polarity == "light" then "light" else "dark";
        font = config.stylix.fonts.monospace.name;
        ui_font = config.stylix.fonts.sansSerif.name;
      };
      # herdr-app rewrites settings.json (zoom, sounds, connection choices), so
      # the managed keys are merged into the file instead of linking it.
      applySettings = pkgs.writeShellApplication {
        name = "herdr-app-apply-settings";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.diffutils
          pkgs.jq
          osConfig.programs.herdr-app.extended.package
        ];
        text = ''
          managed_settings=${managedSettings}
          theme_name=${themeName}

        ''
        + builtins.readFile ./_herdr-app-settings.sh;
      };
    in
    {
      config = lib.mkIf osConfig.programs.herdr-app.extended.enable {
        xdg.configFile."herdr-app/themes/${themeName}.json".source = themeFile;
        home.activation.herdr-app-settings = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          if ! run ${lib.getExe applySettings} ${lib.escapeShellArg "${config.xdg.configHome}/herdr-app"}; then
            warnEcho "herdr-app: applying the managed theme and fonts failed; see the error above"
          fi
        '';
      };
    };
}
