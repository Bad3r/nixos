let
  backupFile =
    pkgs:
    pkgs.writeShellApplication {
      name = "home-manager-backup-file";
      runtimeInputs = [ pkgs.coreutils ];
      text = builtins.readFile ./_backup-file.sh;
    };
in
{
  flake.nixosModules.base =
    { lib, pkgs, ... }:
    {
      # `backupFileExtension` stops the activation when an older backup exists.
      home-manager.backupCommand = lib.getExe (backupFile pkgs);
    };

  perSystem =
    { lib, pkgs, ... }:
    {
      checks."home/backup-file" =
        pkgs.runCommandLocal "home-backup-file-check" { passthru.runtimeCheck = true; }
          ''
            export HOME="$PWD/home [a]*?"
            mkdir -p "$HOME/.config/gtk-3.0"
            printf 'gtk\n' > "$HOME/.config/gtk-3.0/gtk.css"
            ${lib.getExe (backupFile pkgs)} "$HOME/.config/gtk-3.0/gtk.css"
            [ ! -e "$HOME/.config/gtk-3.0/gtk.css" ]
            [ "$(cat "$HOME/.config/home-manager/backups/"*/.config/gtk-3.0/gtk.css)" = gtk ]

            rm -r "$HOME/.config/home-manager"
            for i in 1 2 3 4 5 6 7; do
              mkdir -p "$HOME/.config/home-manager/backups/2020010$i"
              echo "$i" > "$HOME/.config/home-manager/backups/2020010$i/file"
            done
            touch "$HOME/.config/home-manager/backups/20200102/other"
            echo new > "$HOME/file"
            ${lib.getExe (backupFile pkgs)} "$HOME/file"
            [ "$(cat "$HOME/.config/home-manager/backups/"*/file | tr '\n' ' ')" = "4 5 6 7 new " ]
            [ -e "$HOME/.config/home-manager/backups/20200102/other" ]
            [ ! -e "$HOME/.config/home-manager/backups/20200101" ]
            touch "$out"
          '';
    };
}
