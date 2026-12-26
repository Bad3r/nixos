{ config, ... }:
let
  helpers = config.flake.lib.nixos;
in
{
  perSystem =
    { pkgs, ... }:
    {
      # Verify flake.lib.nixos helpers exist
      checks.helpers-exist =
        let
          result =
            if (helpers ? getApp) && (helpers ? getApps) && (helpers ? getAppOr) && (helpers ? hasApp) then
              "ok"
            else
              throw "missing helper(s) under config.flake.lib.nixos";
        in
        builtins.seq result (pkgs.runCommand "helpers-exist-ok" { } "touch $out");
    };
}
