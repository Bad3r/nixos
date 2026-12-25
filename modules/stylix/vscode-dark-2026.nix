# Central VS Code Dark 2026 palette library exposing hex, alpha, ANSI,
# structured RGB, CSS rgb(), and CSV RGB formats derived from the sibling
# private data files.
{ lib, ... }:
let
  hex = import ./_vscode-dark-2026.nix;
  alpha = import ./_vscode-dark-2026-alpha.nix;
  ansi = import ./_vscode-dark-2026-ansi.nix;

  collisions = builtins.attrNames (builtins.intersectAttrs hex alpha);
  allHex =
    if collisions == [ ] then
      hex // alpha
    else
      throw "vscode-dark-2026: duplicate color ids in _vscode-dark-2026.nix and _vscode-dark-2026-alpha.nix: ${toString collisions}";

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
