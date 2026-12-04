{ pkgs, gravityFalls }:
let
  source = pkgs.runCommandLocal "antigravity-template-sources" { } ''
    cp -R ${gravityFalls}/templates "$out"
    chmod -R u+w "$out"
    cp -R ${./templates}/. "$out/"
  '';

  render =
    dir:
    if builtins.isPath dir || (pkgs.lib.isDerivation dir && !(dir.gfsRendered or false)) then
      gravityFalls.lib.renderTemplates "antigravity-templates" dir
    else
      dir;
in
{
  inherit render;
  default = render source;
}
