/*
  Package: spwn
  Description: Launch commands as transient per-user systemd units.
  Documentation: https://www.freedesktop.org/software/systemd/man/latest/systemd-run.html
  Repository: https://github.com/Bad3r/nixos

  Summary:
    * Provides `spwn` for foreground transient user scopes.
    * Provides `spwnd` and `spwn -d` for detached transient user services.

  Options:
    -d, --detached: Create a transient service instead of a foreground scope.
    -v, --verbose: Print human context for the generated unit.
    -h, --help: Print usage information.
    --: Stop option parsing and treat the rest as the command.
*/
_:
let
  SpwnModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.spwn.extended;

      spwnWrapper = pkgs.writeShellApplication {
        name = "spwn";
        text = ''
          systemd_bin=${pkgs.systemd}/bin
        ''
        + builtins.readFile ./_spwn.sh;
      };

      spwndWrapper = pkgs.writeShellApplication {
        name = "spwnd";
        text = ''
          set -euo pipefail

          exec ${lib.getExe spwnWrapper} --detached "$@"
        '';
      };

      spwnCompletion = pkgs.writeTextFile {
        name = "spwn-zsh-completion";
        destination = "/share/zsh/site-functions/_spwn";
        text = builtins.readFile ./_spwn-completion.zsh;
      };
    in
    {
      options.programs.spwn.extended.enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether to enable the spwn transient user unit launcher.";
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [
          spwnWrapper
          spwndWrapper
          spwnCompletion
        ];
      };
    };
in
{
  flake.nixosModules.apps.spwn = SpwnModule;
}
