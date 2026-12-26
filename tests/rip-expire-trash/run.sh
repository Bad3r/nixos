#!/usr/bin/env bash
set -euo pipefail

# Runs the expiry script against a trash filled by the real trash-cli.
test_root=$(mktemp -d)
trap 'chmod -R u+w "$test_root"; rm -r "$test_root"' EXIT
# The space is escaped in mountinfo.
export HOME="$test_root/home dir"
trash="$HOME/.local/share/Trash"
mkdir -p "$HOME/work"
cd "$HOME/work"

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

for name in recent expired .hidden; do
	mkdir -p "$name/src"
	echo content >"$name/src/file"
	touch -d '40 days ago' "$name/src/file"
done
trash-put recent expired .hidden
for name in expired .hidden; do
	sed -i "s/^DeletionDate=.*/DeletionDate=$(date -d '11 days ago' +%FT%T)/" "$trash/info/$name.trashinfo"
done

mkdir "$trash/files/no-record" "$trash/files/.rip-expiring-by-name"
echo content >"$trash/files/no-record/file"

rip-expire-trash "$trash" >"$test_root/output" 2>&1 || fail "exit $?: $(<"$test_root/output")"

[[ $(<"$trash/files/recent/src/file") == content ]] || fail 'a recently trashed directory lost its old file'
[[ -e $trash/info/recent.trashinfo ]] || fail 'a recently trashed directory cannot be restored'
printf 'PASS a recently trashed directory keeps its old files\n'

[[ $(ls -A "$trash/files") == $'.rip-expiring-by-name\nno-record\nrecent' ]] || fail "wrong entries are left: $(ls -A "$trash/files")"
[[ $(ls -A "$trash/info") == recent.trashinfo ]] || fail "wrong records are left: $(ls -A "$trash/info")"
printf 'PASS expired entries are deleted\n'

[[ $(<"$trash/files/no-record/file") == content ]] || fail 'a file without a record was deleted'
rmdir "$trash/files/.rip-expiring-by-name" || fail 'a name like that of a pending deletion was enough to delete'
grep -q 'no record .*/no-record$' "$test_root/output" || fail "$(<"$test_root/output")"
mkdir no-record
trash-put no-record
[[ ! -e $trash/files/no-record/no-record && ! -e $trash/info/no-record.trashinfo ]] ||
	fail 'new trash took the name of an entry without a record'
rm -r "$trash"/files/no-record?* "$trash"/info/no-record?*.trashinfo
printf 'PASS an entry without a record is kept and reported\n'

# trash-empty takes these for the files directory, or the trash itself.
for record in .trashinfo ..trashinfo ...trashinfo; do
	printf '[Trash Info]\nPath=x\nDeletionDate=2020-01-01T00:00:00\n' >"$trash/info/$record"
done
printf '[Trash Info]\nPath=x\nDeletionDate=yesterday\n' >"$trash/info/no-record.trashinfo"
rip-expire-trash "$trash" >"$test_root/output" 2>&1 || fail "exit $?: $(<"$test_root/output")"
[[ $(<"$trash/files/recent/src/file") == content ]] || fail 'a record without a name emptied the trash'
[[ $(grep -c 'not the record of an entry' "$test_root/output") == 3 ]] || fail "$(<"$test_root/output")"
[[ $(<"$trash/files/no-record/file") == content ]] || fail 'a file with an unreadable date was deleted'
rm "$trash"/info/{.,..,...,no-record.}trashinfo
printf 'PASS a record without a name or date deletes nothing\n'

mkdir big
touch big/{1..20000}
trash-put big
sed -i 's/^DeletionDate=.*/DeletionDate=2020-01-01T00:00:00/' "$trash/info/big.trashinfo"
touch -d '1 day ago' "$trash/files/big"
touch "$test_root/start"
rip-expire-trash "$trash" >"$test_root/output" 2>&1 &
while [[ -e $trash/files/big && ! $trash/files/big -nt $test_root/start ]] && kill -0 "$!" 2>/dev/null; do :; done
kill -STOP "$!" || fail "it ended before the restore: $(<"$test_root/output")"
trash-restore "$PWD/big" <<<0 >/dev/null 2>&1 || true
kill -CONT "$!"
wait "$!" || fail "exit $?: $(<"$test_root/output")"
[[ ! -e big ]] || fail 'a directory could be restored while it was being deleted'
left=("$trash"/files/.rip-expiring-*)
[[ ! -e ${left[0]} && ! -e $trash/info/big.trashinfo ]] || fail 'a directory or its record is left'
printf 'PASS a directory cannot be restored while it is being deleted\n'

# A program that can write to the trash swaps its directories for links while the
# script runs. Links to an entry of the same name show which one it deletes.
mkdir -p "$test_root/swap/files" "$test_root/swap/info" "$test_root/victim"
ln -s "$test_root/victim" "$test_root/swap/link"
(
	cd "$test_root/swap"
	while :; do
		mv -T files real && mv -T link files && mv -T files link && mv -T real files
	done
) &
swapper=$!
for _ in {1..60}; do
	echo content >"$test_root/victim/entry"
	printf '[Trash Info]\nPath=x\nDeletionDate=2020-01-01T00:00:00\n' >"$test_root/swap/info/entry.trashinfo"
	rip-expire-trash "$test_root/swap" >/dev/null 2>&1 || true
	[[ -e $test_root/victim/entry ]] || break
done
kill "$swapper"
wait "$swapper" || true
[[ -e $test_root/victim/entry ]] || fail 'a link that replaced the files directory led the deletion elsewhere'
printf 'PASS a link that appears during the run is not followed\n'

# Needs a mount namespace, which not every build sandbox allows.
if unshare -rm true 2>/dev/null; then
	mkdir -p mounted/data "$test_root/volume"
	echo content >"$test_root/volume/file"
	trash-put mounted
	sed -i 's/^DeletionDate=.*/DeletionDate=2020-01-01T00:00:00/' "$trash/info/mounted.trashinfo"
	for mount_point in "$trash/files" "$trash/files/mounted/data"; do
		# shellcheck disable=SC2016 # Expanded by the inner shell.
		if unshare -rm bash -c 'mount --bind "$1" "$2" && exec rip-expire-trash "$3"' _ \
			"$test_root/volume" "$mount_point" "$trash" >"$test_root/output" 2>&1; then
			fail "a mount on $mount_point went unreported"
		fi
		grep -qF "not emptying: $mount_point is still mounted" "$test_root/output" || fail "$(<"$test_root/output")"
		[[ -e $test_root/volume/file && -e $trash/files/mounted ]] || fail "files on a mount on $mount_point were deleted"
	done

	# A folder mounted on the trash itself hides the records.
	mkdir -p "$test_root/folder/files"
	echo content >"$test_root/folder/files/file"
	# shellcheck disable=SC2016 # Expanded by the inner shell.
	unshare -rm bash -c 'mount --bind "$1" "$2" && exec rip-expire-trash "$2"' _ \
		"$test_root/folder" "$trash" 2>"$test_root/output" || fail 'a mount on the trash directory is an error'
	grep -q 'no record .*/file$' "$test_root/output" || fail 'files without an info directory went unreported'
	[[ -e $test_root/folder/files/file ]] || fail 'files on a mount on the trash directory were deleted'
	printf 'PASS a mount on or below the files directory is left alone\n'

	if rip-expire-trash "$trash" "$trash" 2>"$test_root/output"; then fail 'a writable directory elsewhere went unreported'; fi
	grep -qF "$trash is behind a link" "$test_root/output" || fail "$(<"$test_root/output")"
	[[ -e $trash/files/mounted ]] || fail 'an entry was deleted although another directory is writable'
	# shellcheck disable=SC2016 # Expanded by the inner shell.
	unshare -rm bash -c 'mount --bind "$1" "$1" && exec rip-expire-trash "$1/" "$1/"' _ "$trash" ||
		fail 'the entry was not deleted after the unmount'
	[[ ! -e $trash/files/mounted ]] || fail 'the entry is left'
	printf 'PASS nothing is deleted when another directory is writable\n'
else
	printf 'SKIP a mount on or below the files directory: no mount namespace here\n'
fi

# The services can delete these; the test cannot. The second one gets the same
# name, while the first one is left.
for left in 1 2; do
	mkdir -p read-only/src
	touch read-only/src/file
	chmod a-w read-only/src
	trash-put read-only
	sed -i 's/^DeletionDate=.*/DeletionDate=2020-01-01T00:00:00/' "$trash/info/read-only.trashinfo"
	if rip-expire-trash "$trash" >"$test_root/output" 2>&1; then
		fail 'an entry that could not be deleted went unreported'
	fi
	[[ $(grep -c 'left in the trash: .*/\.rip-expiring-[^/]*-read-only: ' "$test_root/output") == "$left" ]] ||
		fail "$(<"$test_root/output")"
	[[ ! -e $trash/info/read-only.trashinfo ]] || fail 'a directory that is partly deleted can be restored'
done
chmod u+w "$trash"/files/.rip-expiring-*/src
rip-expire-trash "$trash" 2>/dev/null || fail 'the directories were not deleted by the next run'
left=("$trash"/files/.rip-expiring-*)
[[ ! -e ${left[0]} ]] || fail 'the next run left a directory'
printf 'PASS an entry that could not be deleted fails the run\n'

mkdir -p "$test_root/kept/files" "$test_root/kept/info" "$test_root/other"
echo content >"$test_root/kept/files/file"
ln -s "$test_root/kept" "$test_root/link"
rip-expire-trash "$test_root/link" 2>/dev/null || fail 'a trash directory that is a link is an error'
rip-expire-trash "$test_root/link/" 2>/dev/null || fail 'a trash directory that is a link is an error'
ln -s "$test_root/kept/files" "$test_root/other/files"
if rip-expire-trash "$test_root/other" 2>/dev/null; then fail 'a linked files directory went unreported'; fi
touch "$test_root/no-directory"
if rip-expire-trash "$test_root/no-directory" 2>"$test_root/output"; then fail 'a file as the trash went unreported'; fi
[[ $(<"$test_root/output") == "not emptying $test_root/no-directory: "* ]] || fail "$(<"$test_root/output")"
[[ -e $test_root/kept/files/file ]] || fail 'files behind a link were deleted'
printf 'PASS links are not followed\n'

rip-expire-trash "$test_root/none" || fail 'a missing trash directory is an error'
printf 'PASS a missing trash directory is fine\n'
