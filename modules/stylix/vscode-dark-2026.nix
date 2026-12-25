# Self-contained VS Code Dark 2026 palette library exposing hex, alpha, ANSI,
# structured RGB, CSS rgb(), and CSV RGB formats derived from
# theme-defaults/themes/2026-dark.json (VS Code 1.151) and workbench defaults.
{ lib, ... }:
let
  # VS Code Dark 2026 colors with no base16 slot, by VS Code color id.
  # Translucent colors are blended over editor.background (base00).
  hex = {
    "foreground" = "#bfbfbf";
    "menu.selectionBorder" = "#3994bc";
    "panelTitle.activeBorder" = "#3994bc";
    "statusBarItem.prominentBackground" = "#3994bc";
    "tab.activeBorderTop" = "#3994bc";
    "textLink.foreground" = "#48a0c7";
    "list.highlightForeground" = "#48a0c7";
    "list.activeSelectionForeground" = "#ededed";
    "quickInputList.focusBackground" = "#297aa0";
    "quickInputList.focusForeground" = "#ffffff";
    "statusBarItem.prominentForeground" = "#ffffff";
    "button.background" = "#297aa0";
    "button.border" = "#297aa0";
    "button.foreground" = "#ffffff";
    "button.hoverBackground" = "#2b7da3";
    "button.secondaryBorder" = "#333536";
    "quickInput.background" = "#202122";
    "editorWidget.background" = "#202122";
    "menu.background" = "#202122";
    "editorSuggestWidget.selectedBackground" = "#414243"; # over editorSuggestWidget.background
    "activityBar.activeBackground" = "#313233";
    "list.inactiveSelectionBackground" = "#2c2d2e";
    "list.focusBackground" = "#383939"; # over sideBar.background (base01)
    "badge.background" = "#307e9f";
    "editor.selectionBackground" = "#245c73";
    "editor.inactiveSelectionBackground" = "#1a333e"; # #27678260 over editor.background (base00)
    "editorBracketMatch.background" = "#1f3e4c"; # #3994bc55 over editor.background (base00)
    "editorGutter.addedBackground" = "#72c892";
    "editorGutter.deletedBackground" = "#f28772";
    "editorIndentGuide.background1" = "#343536"; # #8384854d over editor.background (base00)
    "editorLineNumber.foreground" = "#858889";
    "disabledForeground" = "#555555";
    "input.placeholderForeground" = "#555555";
    "input.border" = "#333536";
    "checkbox.background" = "#242526";
    "checkbox.border" = "#707070";
    "editor.lineHighlightBackground" = "#242526";
    "menubar.selectionBackground" = "#242526";
    "textCodeBlock.background" = "#242526";
    "errorForeground" = "#f48771";
    "inputValidation.infoBackground" = "#1e3a47";
    "charts.red" = "#ef8773";
    "charts.orange" = "#cd861a";
    "charts.yellow" = "#e0b97f";
    "charts.green" = "#86cf86";
    "charts.blue" = "#57a3f8";
    "charts.purple" = "#ad80d7";
    "list.warningForeground" = "#e5ba7d";
    "notificationsWarningIcon.foreground" = "#cca700";
    "notificationsInfoIcon.foreground" = "#3a94bc";
    "token.comment" = "#8b949e"; # comment token
    "token.debug" = "#b267e6"; # token.debug-token
    "token.error" = "#f44747"; # token.error-token
    "token.info" = "#6796e6"; # token.info-token
    "token.string" = "#a5d6ff"; # string token
    "gitDecoration.addedResourceForeground" = "#73c991";
    "diffEditor.insertedLineBackground" = "#17231a";
    "diffEditor.removedLineBackground" = "#2d1919";
    "diffEditor.insertedTextBackground" = "#2a4c2d"; # over diffEditor.insertedLineBackground
    "diffEditor.removedTextBackground" = "#693331"; # over diffEditor.removedLineBackground
    "chat.requestBubbleBackground" = "#242526";
    "chat.requestBubbleHoverBackground" = "#323233";
  };

  # Translucent VS Code Dark 2026 colors (#rrggbbaa) by VS Code color id.
  alpha = {
    "button.secondaryHoverBackground" = "#ffffff10";
    "dialog.modalBackdrop" = "#00000080"; # workbench.desktop.main.css .dialog-modal-block.dimmed
    "focusBorder" = "#3994bcb3";
    "list.activeSelectionBackground" = "#ffffff22";
    "list.hoverBackground" = "#ffffff14";
    "menu.selectionBackground" = "#3994bc26";
    "scrollbar.shadow" = "#191b1d4d";
    "scrollbarSlider.activeBackground" = "#a8a9aa9c";
    "scrollbarSlider.background" = "#a8a9aa85";
    "scrollbarSlider.hoverBackground" = "#a8a9aa90";
    "toolbar.activeBackground" = "#ffffff33";
    "tree.tableOddRowsBackground" = "#bfbfbf0a"; # workbench default: foreground at 4%
    "widget.shadow" = "#0000005c"; # workbench default: black at 36%
  };

  # VS Code Dark 2026 terminal ANSI palette (color0-color15).
  # 2026-dark.json overrides no terminal.ansi* keys, so these are VS Code's
  # built-in dark terminal defaults (VS Code 1.150.0 workbench.desktop.main.js).
  ansi = [
    "#000000" # terminal.ansiBlack
    "#cd3131" # terminal.ansiRed
    "#0dbc79" # terminal.ansiGreen
    "#e5e510" # terminal.ansiYellow
    "#2472c8" # terminal.ansiBlue
    "#bc3fbc" # terminal.ansiMagenta
    "#11a8cd" # terminal.ansiCyan
    "#e5e5e5" # terminal.ansiWhite
    "#666666" # terminal.ansiBrightBlack
    "#f14c4c" # terminal.ansiBrightRed
    "#23d18b" # terminal.ansiBrightGreen
    "#f5f543" # terminal.ansiBrightYellow
    "#3b8eea" # terminal.ansiBrightBlue
    "#d670d6" # terminal.ansiBrightMagenta
    "#29b8db" # terminal.ansiBrightCyan
    "#e5e5e5" # terminal.ansiBrightWhite
  ];

  collisions = builtins.attrNames (builtins.intersectAttrs hex alpha);
  allHex =
    if collisions == [ ] then
      hex // alpha
    else
      throw "vscode-dark-2026: duplicate color ids in hex and alpha: ${toString collisions}";

  # Parse #rrggbb into { r, g, b } or #rrggbbaa into { r, g, b, a }.
  toRgb =
    color:
    let
      len = builtins.stringLength color;
      r = lib.fromHexString (builtins.substring 1 2 color);
      g = lib.fromHexString (builtins.substring 3 2 color);
      b = lib.fromHexString (builtins.substring 5 2 color);
    in
    if builtins.substring 0 1 color != "#" || (len != 7 && len != 9) then
      throw "vscode-dark-2026.toRgb: expected #rrggbb or #rrggbbaa, got ${color}"
    else if len == 7 then
      { inherit r g b; }
    else
      {
        inherit r g b;
        a = lib.fromHexString (builtins.substring 7 2 color);
      };

  # Format #rrggbb as "rgb(r g b)" or #rrggbbaa as "rgb(r g b / N%)".
  toCssRgb =
    color:
    let
      c = toRgb color;
    in
    if c ? a then
      "rgb(${toString c.r} ${toString c.g} ${toString c.b} / ${toString ((c.a * 100 + 127) / 255)}%)"
    else
      "rgb(${toString c.r} ${toString c.g} ${toString c.b})";

  # Format opaque #rrggbb as "r,g,b" for INI-style schemes such as kdeglobals.
  toRgbCsv =
    color:
    let
      c = toRgb color;
    in
    if c ? a then
      throw "vscode-dark-2026.toRgbCsv: expected opaque #rrggbb, got ${color}"
    else
      "${toString c.r},${toString c.g},${toString c.b}";
in
{
  options.flake.lib.vscodeDark2026 = lib.mkOption {
    type = lib.types.attrsOf lib.types.anything;
    readOnly = true;
    description = "VS Code Dark 2026 palette in hex, alpha, ANSI, RGB attrset, CSS rgb(), and CSV RGB forms.";
  };

  config.flake.lib.vscodeDark2026 = {
    inherit
      hex
      alpha
      ansi
      toRgb
      toCssRgb
      toRgbCsv
      ;
    rgb = lib.mapAttrs (_: toRgb) allHex;
    cssRgb = lib.mapAttrs (_: toCssRgb) allHex;
    rgbCsv = lib.mapAttrs (_: toRgbCsv) hex;
  };
}
