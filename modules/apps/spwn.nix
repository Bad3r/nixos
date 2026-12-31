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
        runtimeInputs = [
          pkgs.coreutils
          pkgs.systemd
          pkgs.util-linux
        ];
        text = builtins.readFile ./_spwn.sh;
      };

      spwndWrapper = pkgs.writeShellApplication {
        name = "spwnd";
        runtimeInputs = [ spwnWrapper ];
        text = ''
          set -euo pipefail

          exec spwn --detached "$@"
        '';
      };

      spwnCompletion = pkgs.writeTextFile {
        name = "spwn-zsh-completion";
        destination = "/share/zsh/site-functions/_spwn";
        text = ''
          #compdef spwn spwnd

          _spwn() {
            local context state line curcontext="$curcontext"
            typeset -A opt_args

            _arguments -C -S -A '-*' \
              '(- *)'{-h,--help}'[print help and exit]' \
              '(-d --detached)'{-d,--detached}'[create a detached transient service]' \
              '(-v --verbose)'{-v,--verbose}'[print generated unit context]' \
              '--[stop option parsing]' \
              '1:command:_command_names -e' \
              '*::argument:_normal'
          }

          _spwn "$@"
        '';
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
