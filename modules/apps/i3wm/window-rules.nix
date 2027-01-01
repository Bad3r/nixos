# i3 workspace assignments and named per-window rules.
{ config, ... }:
let
  inherit (config.flake.lib) octicons;
in
{
  flake.homeManagerModules.apps.i3-config =
    {
      config,
      lib,
      ...
    }:
    let
      cfg = config.gui.i3;
      workspaceName = octicons.nameOf;
      # Quarter-screen geometry calculations (all derived from config options)
      # Width:  screenWidth/2 - borderWidth*2  (gap on both sides of center split)
      # Height: screenHeight/2 - fontSize*2 - 1  (account for bar area)
      # X:      screenWidth/2 + borderWidth  (start just past center)
      # Y:      barHeight  (start below status bar)
      qWidth = toString ((cfg.screenWidth / 2) - (cfg.borderWidth * 2));
      qHeight = toString ((cfg.screenHeight / 2) - (cfg.fontSize * 2) - 1);
      xPos = toString ((cfg.screenWidth / 2) + cfg.borderWidth);
      yPos = toString cfg.barHeight;

      topRight = "resize set ${qWidth} px ${qHeight} px, move position ${xPos} px ${yPos} px";
      onePassword = "resize set 949 px 765 px, move position center";
      # Mapped width of the non-resizable window; its content exceeds the 450 px the app requests.
      protonvpnX = toString (cfg.screenWidth - 502 - (cfg.borderWidth * 2) - 1);
      nativeRules = lib.filterAttrs (
        _: rule: rule.enable && rule.condition && rule.processArgs == [ ]
      ) cfg.windowRules;
      orderedRules = lib.sort (a: b: a.order < b.order) (lib.mapAttrsToList (_: rule: rule) nativeRules);
    in
    {
      options.gui.i3.windowRules = lib.mkOption {
        default = { };
        description = ''
          Named i3 window rules, sorted by order, then name, after default styling.
          Rules with processArgs are handled by the process-aware window-rule service.
        '';
        type = lib.types.attrsOf (
          lib.types.submodule {
            options = {
              enable = lib.mkOption {
                type = lib.types.bool;
                default = true;
                description = "Whether to apply this window rule.";
              };
              condition = lib.mkOption {
                type = lib.types.bool;
                default = true;
                description = "Host prerequisites for applying this rule, independent of the enable preference.";
              };
              criteria = lib.mkOption {
                type = lib.types.attrsOf (lib.types.either lib.types.str lib.types.bool);
                description = "i3 criteria that must all match the window.";
              };
              command = lib.mkOption {
                type = lib.types.str;
                default = "floating enable";
                description = "i3 command to run for matching windows.";
              };
              processArgs = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
                description = "Exact arguments that must also occur in the window owner's command line.";
              };
              order = lib.mkOption {
                type = lib.types.int;
                default = 1000;
                description = "Execution order within native or process rules; lower values run first.";
              };
            };
          }
        );
      };

      config = lib.mkIf config.xsession.windowManager.i3.enable {
        gui.i3.windowRules =
          lib.mapAttrs
            (
              _:
              lib.mapAttrs (
                key: value:
                if key == "criteria" then
                  lib.mapAttrs (_: lib.mkDefault) value
                else if key == "condition" then
                  value
                else
                  lib.mkDefault value
              )
            )
            {
              calendar = {
                # gsimplecal owns placement through mainwindow_position and mainwindow_yoffset.
                criteria.class = "(?i)^gsimplecal$";
                command = "floating enable, border none";
              };
              devtools = {
                # The browser's class; only the instance names the separate window.
                criteria.instance = "(?i)^devtools$";
                command = "floating enable, ${topRight}";
              };
              dialog = {
                order = 900;
                criteria.window_type = "dialog";
                command = "floating enable, focus";
              };
              one-password = {
                criteria.class = "(?i)^com\\.onepassword\\.OnePassword$";
                command = "floating enable, ${onePassword}";
              };
              popup = {
                order = 900;
                criteria.window_role = "(?i)^pop-?up$";
              };
              protonvpn = {
                criteria.class = "(?i)^protonvpn-app$";
                command = "floating enable, move position ${protonvpnX} px ${yPos} px";
              };
              settings-dialog = {
                # pinentry-dispatch runs bin/pinentry with --inherit-argv0, so WM_CLASS is pinentry.
                criteria.class = "(?i)^(?:qt[56]ct|pinentry)$";
                command = "floating enable, focus";
              };
              steam-americas = {
                criteria = {
                  class = "steam_app_default";
                  title = "^Americas";
                };
                command = "fullscreen enable";
              };
              toolbox = {
                order = 900;
                criteria.window_role = "(?i)^toolbox$";
              };
              utility = {
                order = 900;
                criteria.window_type = "utility";
              };
              volume-control = {
                criteria.class = "(?i)^pwvucontrol$";
                command = "floating enable, ${topRight}";
              };
              whatsappgo = {
                criteria = {
                  class = "(?i)^whatsappgo$";
                  window_type = "normal";
                };
                command = "floating enable, ${topRight}";
              };
            };

        xsession.windowManager.i3.config = {
          assigns = lib.mkOptionDefault {
            "number \"${workspaceName 2}\"" = [ { class = "(?i)^${cfg.browserClass}$"; } ];
          };
          window.commands = [
            {
              criteria.urgent = "latest";
              command = "focus";
            }
            {
              # Named rules follow so borderless exceptions override this default.
              criteria.all = true;
              command = ''border pixel ${toString cfg.borderWidth}, title_format "<b>%title</b>", title_window_icon padding 3px'';
            }
          ]
          ++ map (rule: { inherit (rule) criteria command; }) orderedRules;
        };
      };
    };
}
