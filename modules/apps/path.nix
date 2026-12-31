/*
  Package: path
  Description: Interactive shell function that resolves paths and copies a comma-delimited result to the X clipboard.
  Repository: https://github.com/Bad3r/nixos

  Summary:
    * Prints each resolved absolute path to stdout.
*/
_:
let
  PathModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.path.extended;
      realpathBin = lib.getExe' pkgs.coreutils "realpath";
      xselBin = lib.getExe' cfg.package "xsel";

      pathFunction = ''
        _path_realpath=${realpathBin}
        _path_xsel=${xselBin}

      ''
      + builtins.readFile ./_path.sh;

      # On fpath, so it registers under whichever compinit runs: the global one or a user's own.
      zshCompletion = pkgs.writeTextDir "share/zsh/site-functions/_path" ''
        #compdef path
        _files
      '';

      bashCompletion = ''
        if [ -n "''${BASH_VERSION-}" ]; then
          complete -o default -o bashdefault path 2>/dev/null || true
        fi
      '';
    in
    {
      options.programs.path.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            Whether to install the `path` interactive shell function in zsh
            and bash. The xsel dependency is pinned via
            `programs.path.extended.package` and is not resolved from the
            user's PATH.
          '';
        };

        package = lib.mkPackageOption pkgs "xsel" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ zshCompletion ];

        programs.zsh.interactiveShellInit = lib.mkAfter pathFunction;

        programs.bash.interactiveShellInit = lib.mkAfter ''
          ${pathFunction}
          ${bashCompletion}
        '';
      };
    };
in
{
  flake.nixosModules.apps.path = PathModule;
}
