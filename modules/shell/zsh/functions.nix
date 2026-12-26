{
  flake.homeManagerModules.zsh =
    { lib, pkgs, ... }:
    let
      cp-progress = pkgs.callPackage ../../../packages/cp-progress { };
      functionsDir = ./functions;
    in
    {
      programs.zsh = {
        # Each file under ./functions is one autoloaded function, named after the file.
        siteFunctions = lib.mapAttrs (name: _: builtins.readFile (functionsDir + "/${name}")) (
          builtins.readDir functionsDir
        );

        # d's select prompt.
        localVariables.PS3 = "❯ ";

        initContent = lib.mkMerge [
          (lib.mkOrder 1000 ''
            cpv() { rsync -av --ignore-times -HAX -hhh --out-format="[%t] %o: '%n', size %''''b, Last Modified: %M" "$@" }
            mv() { if (( $# == 1 )); then command mv -vi "$1" .; else command mv -vi "$@"; fi }
            compdef _files cpv
            # An agent's snapshot of this shell has no terminal and keeps the plain cp.
            if [[ -t 1 && -t 2 ]]; then
              function cp { ${lib.getExe cp-progress} "$@" }
            fi
          '')

          ''
            set_win_title() { print -Pn "\e]0; %n@%m:%~ \a" }
            precmd_functions+=(set_win_title)
          ''
        ];
      };
    };
}
