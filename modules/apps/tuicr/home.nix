{ config, inputs, ... }:
let
  vscode = config.flake.lib.vscodeDark2026.hex;
in
{
  flake.homeManagerModules.apps.tuicr =
    {
      config,
      osConfig,
      lib,
      pkgs,
      ...
    }:
    let
      enabled = lib.attrByPath [ "programs" "tuicr" "extended" "enable" ] false osConfig;
      colors = config.lib.stylix.colors;
      hex = name: "#${colors.${name}}";

      # tuicr has no Stylix target. Diff backgrounds tint the editor background
      # with the add/delete color, as the bundled themes do.
      channels = [
        "r"
        "g"
        "b"
      ];
      blend =
        base: accent: percent:
        let
          mix =
            ch:
            (lib.toInt colors."${base}-rgb-${ch}") * (100 - percent) / 100
            + (lib.toInt colors."${accent}-rgb-${ch}") * percent / 100;
          pad = n: lib.fixedWidthString 2 "0" (lib.toHexString n);
        in
        "#" + lib.toLower (lib.concatMapStrings (ch: pad (mix ch)) channels);

      syntaxFile = "stylix.tmTheme";
      theme = {
        panel_bg = hex "base00";
        bg_highlight = hex "base02";
        fg_primary = hex "base05";
        fg_secondary = hex "base04";
        fg_dim = hex "base03";

        diff_add = hex "base0B";
        diff_add_bg = blend "base00" "base0B" 15;
        diff_del = hex "base08";
        diff_del_bg = blend "base00" "base08" 15;
        diff_context = hex "base05";
        diff_hunk_header = hex "base0D";
        expanded_context_fg = hex "base03";

        syntax_add_bg = blend "base00" "base0B" 15;
        syntax_del_bg = blend "base00" "base08" 15;
        syntax_theme = syntaxFile;

        file_added = hex "base0B";
        file_modified = hex "base0A";
        file_deleted = hex "base08";
        file_renamed = hex "base0E";

        reviewed = hex "base0B";
        pending = hex "base0A";

        comment_note = hex "base0D";
        comment_suggestion = hex "base0C";
        comment_issue = hex "base08";
        comment_praise = hex "base0B";

        border_focused = vscode."statusBarItem.prominentBackground";
        border_unfocused = hex "base02";
        status_bar_bg = hex "base01";
        cursor_color = hex "base0A";
        cursor_line_bg = vscode."editor.lineHighlightBackground";
        branch_name = hex "base0D";
        help_indicator = hex "base03";

        message_info_fg = hex "base00";
        message_info_bg = hex "base0D";
        message_warning_fg = hex "base00";
        message_warning_bg = hex "base0A";
        message_error_fg = hex "base00";
        message_error_bg = hex "base08";
        update_badge_fg = hex "base00";
        update_badge_bg = hex "base0A";

        mode_fg = vscode."statusBarItem.prominentForeground";
        mode_bg = vscode."statusBarItem.prominentBackground";
      };
    in
    {
      config = lib.mkIf enabled {
        programs.tuicr = {
          enable = true;
          # The package comes from the NixOS app module.
          package = null;
          settings = {
            theme = "stylix";
            # The Nix-managed binary cannot update itself.
            no_update_check = true;
          };
          themes.stylix = (pkgs.formats.toml { }).generate "tuicr-stylix-theme.toml" theme;
        };

        # The theme file resolves syntax_theme beside itself.
        xdg.configFile."tuicr/themes/${syntaxFile}".source = colors {
          template = "${inputs.stylix}/modules/bat/base16-stylix.tmTheme.mustache";
          extension = ".tmTheme";
        };
      };
    };
}
