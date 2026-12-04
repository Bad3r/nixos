{ pkgs, gravityFalls }:
let
  render =
    dir:
    if builtins.isPath dir || (pkgs.lib.isDerivation dir && !(dir.gfsRendered or false)) then
      gravityFalls.lib.renderTemplates "antigravity-templates" dir
    else
      dir;
in
{
  inherit render;
  default = render ./templates;
}
