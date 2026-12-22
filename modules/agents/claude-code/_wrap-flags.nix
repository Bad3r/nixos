# Wrapper flags baked into the Nix-installed claude binary (nixos.nix) and
# exercised by claude-code/launcher-env in checks.nix.
{ lib }:
let
  claudeEnv = import ./_env.nix;

  # ccOnly names are left to the caller: the cc launcher exports them.
  setFlags = lib.concatStringsSep " " (
    lib.mapAttrsToList (
      name: value:
      let
        flag = if lib.elem name claudeEnv.callerOverridable then "--set-default" else "--set";
      in
      "${flag} ${name} ${lib.escapeShellArg value}"
    ) (builtins.removeAttrs claudeEnv.vars claudeEnv.ccOnly)
  );

  # Includes ccOnly, so the inner wrapper cannot set those either.
  strippedNames = lib.attrNames claudeEnv.vars ++ [ "DISABLE_NON_ESSENTIAL_MODEL_CALLS" ];
in
{
  inherit
    setFlags
    strippedNames
    ;
}
