# shellcheck shell=bash
# Home Manager runs this on each file that is in the way of one of its links,
# after it has checked all of them.
relative=${1#"$HOME"/}
backup="$HOME/.config/home-manager/backups/$(date +%Y%m%d_%H%M%S)/$relative"
mkdir -p "$(dirname "$backup")"
echo "Moving $1 to $backup"
mv -nT -- "$1" "$backup"
