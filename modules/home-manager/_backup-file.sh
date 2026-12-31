# shellcheck shell=bash
# Home Manager runs this on each file that is in the way of one of its links,
# after it has checked all of them.
relative=${1#"$HOME"/}
backups="$HOME/.config/home-manager/backups"
backup="$backups/$(date +%Y%m%d_%H%M%S)/$relative"
mkdir -p "$(dirname "$backup")"
echo "Moving $1 to $backup"
mv --backup=numbered -T -- "$1" "$backup"

# Browser extensions replace their link whenever they save, so keep five backups.
copies=("$backups"/*/"$relative")
excess=$((${#copies[@]} > 5 ? ${#copies[@]} - 5 : 0))
cd "$backups" || exit
for old in "${copies[@]:0:excess}"; do
	rm -r -- "$old"
	rmdir -p --ignore-fail-on-non-empty -- "$(dirname "${old#"$backups"/}")"
done
