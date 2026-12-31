# shellcheck shell=bash
# modules/home-manager/backup-file.nix sets backup_file.
# shellcheck disable=SC2154
export HOME="$PWD/home [a]*?"
mkdir -p "$HOME/.config/gtk-3.0"
printf 'gtk\n' >"$HOME/.config/gtk-3.0/gtk.css"
"$backup_file" "$HOME/.config/gtk-3.0/gtk.css"
[ ! -e "$HOME/.config/gtk-3.0/gtk.css" ]
[ "$(cat "$HOME/.config/home-manager/backups/"*/.config/gtk-3.0/gtk.css)" = gtk ]

rm -r "$HOME/.config/home-manager"
for i in 1 2 3 4 5 6 7; do
	mkdir -p "$HOME/.config/home-manager/backups/2020010$i"
	echo "$i" >"$HOME/.config/home-manager/backups/2020010$i/file"
done
touch "$HOME/.config/home-manager/backups/20200102/other"
echo new >"$HOME/file"
"$backup_file" "$HOME/file"
[ "$(cat "$HOME/.config/home-manager/backups/"*/file | tr '\n' ' ')" = "4 5 6 7 new " ]
[ -e "$HOME/.config/home-manager/backups/20200102/other" ]
[ ! -e "$HOME/.config/home-manager/backups/20200101" ]
touch "$out"
