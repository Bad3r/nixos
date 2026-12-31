/*
  Package: cpc
  Description: Shell function that runs a command and copies the command and its output to the X clipboard.
  Repository: https://github.com/Bad3r/nixos

  Summary:
    * Shows the output live and copies it as a `<command>`/`<output>` tagged record.

  Notes:
    * Captured programs see a pipe, so they drop color and paging.
    * Sudo password prompts are not captured.
*/
_:
let
  cpcModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.cpc.extended;
      xselBin = lib.getExe' cfg.package "xsel";

      cpcFunction = "_cpc_xsel=${xselBin}\n\n" + builtins.readFile ./_cpc.sh;
    in
    {
      options.programs.cpc.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            Whether to install the `cpc` interactive shell function in zsh
            and bash. The xsel dependency is pinned via
            `programs.cpc.extended.package` and is not resolved from the
            user's PATH.
          '';
        };

        package = lib.mkPackageOption pkgs "xsel" { };
      };

      config = lib.mkIf cfg.enable {
        programs.zsh.interactiveShellInit = lib.mkAfter cpcFunction;
        programs.bash.interactiveShellInit = lib.mkAfter cpcFunction;
      };
    };
in
{
  flake.nixosModules.apps.cpc = cpcModule;

  perSystem =
    { pkgs, ... }:
    {
      checks."apps/cpc-interrupt" =
        pkgs.runCommand "cpc-interrupt"
          {
            passthru.runtimeCheck = true;
            nativeBuildInputs = [ pkgs.zsh ];
          }
          ''
            bash ${./_cpc-check.sh} ${./_cpc.sh}
            touch "$out"
          '';
    };
}
