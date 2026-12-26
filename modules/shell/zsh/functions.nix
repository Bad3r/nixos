{
  flake.homeManagerModules.zsh =
    { lib, ... }:
    let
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
            # rsync gives other meanings to cp's options: -n is a dry run and -i does
            # not ask. It also skips a file whose size and mtime match the target.
            # A colon names a remote host to it, a slash after a source directory
            # means its contents, a missing destination directory is created, and a
            # single argument is listed.
            cp() {
              if [[ $# -lt 2 || -n ''${(M)@:#(-*|*:*)} || -n ''${(M)@[1,-2]:#*/} ]] ||
                [[ ! -e ''${@[-1]} && ( $# -gt 2 || -d $1 || ''${@[-1]} == */ ) ]]; then
                command cp -av "$@"
                return
              fi
              rsync -lav --ignore-times -HAX -hhh --progress "$@"
            }
            cpv() { rsync -av --ignore-times -HAX -hhh --out-format="[%t] %o: '%n', size %''''b, Last Modified: %M" "$@" }
            mv() { if (( $# == 1 )); then command mv -vi "$1" .; else command mv -vi "$@"; fi }
            compdef _files cp cpv
          '')

          ''
            set_win_title() { print -Pn "\e]0; %n@%m:%~ \a" }
            precmd_functions+=(set_win_title)
          ''
        ];
      };
    };
}
