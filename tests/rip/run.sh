#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(mktemp -d)" && pwd -P)
trap 'chmod -R u+w "$root"; rm -r "$root"' EXIT
export HOME=$root XDG_DATA_HOME=$root/share

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

mkdir -p "$root/real/dir"
ln -s real "$root/link"
cd "$root/link"

touch old.txt
rip old.txt
rip -s | grep -Fq "$root/real/old.txt" || fail 'a directory entered through a link lists nothing'
printf 'PASS files trashed from a linked directory are listed\n'

rip -u old.txt <<<0
[[ -e $root/real/old.txt ]] || fail 'the file was not restored'
printf 'PASS a file is restored through a linked directory\n'

ln -s dir dir-link
for path in dir-link dir old.txt missing; do
	if rip -u "$path" >"$root/output" 2>&1; then fail "$path counted as restored"; fi
	grep -Fxq "rip: '$path' was not restored" "$root/output" || fail "$path was not reported"
done
printf 'PASS a path without a trash entry is not reported as restored\n'

touch dir/nested $'line\n'
rip dir/nested $'line\n'
rip -u dir <<<0
[[ -e dir/nested ]] || fail 'the nested file was not restored'
rip -u $'line\n' <<<0
[[ -e $'line\n' ]] || fail 'the name with a newline was not restored'
printf 'PASS nested files and odd names count as restored\n'

echo new >taken
rip taken
echo other >taken
if rip -u taken <<<0; then fail 'an occupied path counted as restored'; fi
[[ $(<taken) == other ]] || fail 'an existing file was replaced'
printf 'PASS a restore never replaces a file\n'

touch wanted scratch
rip wanted
if { rip scratch && echo; } | rip -u wanted; then fail 'a declined restore counted as success'; fi
printf 'PASS a trash that changes during the prompt does not hide a failed restore\n'

# The same with a file at the original path, which alone does not mean a restore.
touch wanted scratch
if { rip scratch && echo; } | rip -u wanted; then fail 'a declined restore onto a file counted as success'; fi
mkdir full
touch full/kept full/wanted full/scratch
rip full/wanted
if { rip full/scratch && echo; } | rip -u full; then fail 'a declined restore into a directory counted as success'; fi
rip -u full/scratch <<<0
# The picker sorts by the second of the removal.
sleep 1
{ rip full/kept && echo 0; } | rip -u full || fail 'a restore into a directory that lost another file was not counted'
[[ -e full/wanted ]] || fail 'the file in the directory was not restored'
printf 'PASS only an entry of the wanted path counts as its restore\n'

export XDG_DATA_HOME=$root/share-of-root
touch from-root
rip from-root
rip -u / <<<0 || fail 'a restore from / was not counted'
[[ -e from-root ]] || fail 'the file was not restored from /'
printf 'PASS a restore from / counts\n'

touch inspected
rip -i -f missing inspected >"$root/output" 2>&1 || fail 'a missing operand stopped -i'
[[ ! -e inspected ]] || fail 'the file next to a missing operand was not trashed'
grep -Fq inspected "$root/output" || fail '-i did not show the file'
if grep -Fq missing "$root/output"; then fail '-f did not silence the missing operand'; fi
printf 'PASS -i goes on past a missing operand\n'

: >-
rip - || fail 'a file named - was not accepted'
[[ ! -e ./- ]] || fail 'a file named - was not trashed'
printf 'PASS a file named - is trashed\n'

rip -rf >"$root/output" 2>&1 || fail 'rm -rf without operands failed'
[[ ! -s $root/output ]] || fail 'rm -rf without operands printed something'
if rip >/dev/null 2>"$root/output"; then fail 'rip without operands succeeded'; fi
grep -Fq Usage: "$root/output" || fail 'rip without operands did not print the help'
printf 'PASS only -f allows an empty operand list\n'

touch -- -dashed between
rip -- -dashed between
rip -u -- -dashed <<<0 || fail 'a name with a dash was not restored after --'
rip -u -v between <<<0 || fail 'a flag between -u and the path stopped the restore'
[[ -e ./-dashed && -e between ]] || fail 'the files were not restored'
printf 'PASS -u takes its paths from anywhere on the line\n'

touch inspected
rip inspected
for mode in --empty-trash -s -u; do
	if rip -i -f "$mode" >"$root/output" 2>&1 <<<0; then fail "-i was accepted with $mode"; fi
	grep -Fq 'conflicting modes' "$root/output" || fail "-i with $mode did not name the conflict"
done
rip -s | grep -Fq inspected || fail 'a rejected --empty-trash emptied the trash'
printf 'PASS -i is rejected outside of trashing\n'

rip --help 2>/dev/null | grep -F -- --graveyard >/dev/null || fail 'the help is not on stdout'
printf 'PASS the help can be piped\n'

touch elsewhere
rip "--graveyard=~/other-trash" elsewhere
[[ ! -e '~' ]] || fail '--graveyard=~/ made a directory named ~'
[[ -e $HOME/other-trash/files/elsewhere ]] || fail '--graveyard=~/ is not below the home directory'
rip "--graveyard=~/other-trash" -u elsewhere <<<0
[[ -e elsewhere ]] || fail 'the file was not restored from ~/other-trash'
printf 'PASS --graveyard= accepts ~\n'
