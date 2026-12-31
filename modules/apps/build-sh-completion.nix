/*
  Package: build-sh-completion
  Description: Zsh completion for this flake's ./build.sh helper.
  Repository: https://github.com/Bad3r/nixos

  Summary:
    * Completes build.sh flags and `--host` names.
*/
_:
let
  # Bound here rather than inline in the option default so the parse check below
  # renders the same expression the hosts install. Nothing in the text is a Nix
  # antiquotation, so this needs no module evaluation and the check stays out of
  # a NixOS configuration.
  mkBuildShCompletionPackage =
    pkgs:
    pkgs.writeTextFile {
      name = "build-sh-zsh-completion";
      destination = "/share/zsh/site-functions/_build_sh";
      text = builtins.readFile ./_build-sh-completion.zsh;
    };

  BuildShCompletionModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.build-sh-completion.extended;
    in
    {
      options.programs.build-sh-completion.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable the _build_sh zsh completion.";
        };

        package = lib.mkOption {
          type = lib.types.package;
          default = mkBuildShCompletionPackage pkgs;
          defaultText = lib.literalExpression "pkgs.writeTextFile { ... installs _build_sh ... }";
          description = "Derivation providing the zsh completion file for build.sh.";
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  perSystem =
    { pkgs, ... }:
    {
      # Nothing else parses this file. build-sh-completion-sync reads the flag
      # names out of the _arguments block with a grep and never reaches
      # _build_sh_hosts, so a dropped fi or esac in the host lookup shipped and
      # surfaced only where compinit autoloads it, which fails quietly: the
      # completion just stops offering hosts.
      #
      # zsh -n parses without executing, so _describe, _arguments and _files
      # being undefined here costs nothing and only real syntax errors fail.
      checks."apps/build-sh-completion-zsh-parse" =
        pkgs.runCommand "build-sh-completion-zsh-parse"
          {
            # Opts this check into the build step in .github/workflows/check.yml,
            # which is what runs it: the flake-check step only forces drvPaths,
            # and the assertion is in the build. passthru rather than a plain
            # attr, since runCommand's second argument is derivationArgs and a
            # plain one would join the derivation hash.
            passthru.runtimeCheck = true;
            nativeBuildInputs = [ pkgs.zsh ];
          }
          ''
            zsh -n ${mkBuildShCompletionPackage pkgs}/share/zsh/site-functions/_build_sh
            touch "$out"
          '';
    };

  flake.nixosModules.apps.build-sh-completion = BuildShCompletionModule;
}
