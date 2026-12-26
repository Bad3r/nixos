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

for name in recent expired .hidden read-only; do
	mkdir -p "$name/src"
	echo content >"$name/src/file"
	touch -d '40 days ago' "$name/src/file"
done
trash-put recent expired .hidden
for name in expired .hidden; do
	sed -i "s/^DeletionDate=.*/DeletionDate=$(date -d '11 days ago' +%FT%T)/" "$trash/info/$name.trashinfo"
done

mkdir "$trash/files/no-record"
echo content >"$trash/files/no-record/file"

rip-expire-trash "$trash" >"$test_root/output" 2>&1 || fail "exit $?: $(<"$test_root/output")"

[[ $(<"$trash/files/recent/src/file") == content ]] || fail 'a recently trashed directory lost its old file'
[[ -e $trash/info/recent.trashinfo ]] || fail 'a recently trashed directory cannot be restored'
printf 'PASS a recently trashed directory keeps its old files\n'

[[ $(ls -A "$trash/files") == recent ]] || fail "expired entries are left: $(ls -A "$trash/files")"
printf 'PASS expired entries and those without a record are deleted\n'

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
		grep -qF "not emptying: ${mount_point// /\\040} is still mounted" "$test_root/output" || fail "$(<"$test_root/output")"
		[[ -e $test_root/volume/file && -e $trash/files/mounted ]] || fail "files on a mount on $mount_point were deleted"
	done
	printf 'PASS a mount on or below the files directory is left alone\n'

	if rip-expire-trash "$trash" "$trash" 2>"$test_root/output"; then fail 'a writable directory elsewhere went unreported'; fi
	grep -qF "$trash is behind a link" "$test_root/output" || fail "$(<"$test_root/output")"
	[[ -e $trash/files/mounted ]] || fail 'an entry was deleted although another directory is writable'
	# shellcheck disable=SC2016 # Expanded by the inner shell.
	unshare -rm bash -c 'mount --bind "$1" "$1" && exec rip-expire-trash "$1" "$1"' _ "$trash" ||
		fail 'the entry was not deleted after the unmount'
	[[ ! -e $trash/files/mounted ]] || fail 'the entry is left'
	printf 'PASS nothing is deleted when another directory is writable\n'
else
	printf 'SKIP a mount on or below the files directory: no mount namespace here\n'
fi

# The services can delete this one; the test cannot.
chmod a-w read-only/src
trash-put read-only
sed -i 's/^DeletionDate=.*/DeletionDate=2020-01-01T00:00:00/' "$trash/info/read-only.trashinfo"
if rip-expire-trash "$trash" >"$test_root/output" 2>&1; then
	fail 'an entry that could not be deleted went unreported'
fi
grep -q 'left in the trash: .*/read-only$' "$test_root/output" || fail "$(<"$test_root/output")"
printf 'PASS an entry that could not be deleted fails the run\n'

mkdir -p "$test_root/kept/files" "$test_root/kept/info" "$test_root/other"
echo content >"$test_root/kept/files/file"
ln -s "$test_root/kept" "$test_root/link"
rip-expire-trash "$test_root/link" 2>/dev/null || fail 'a trash directory that is a link is an error'
ln -s "$test_root/kept/files" "$test_root/other/files"
if rip-expire-trash "$test_root/other" 2>/dev/null; then fail 'a linked files directory went unreported'; fi
[[ -e $test_root/kept/files/file ]] || fail 'files behind a link were deleted'
printf 'PASS links are not followed\n'

rip-expire-trash "$test_root/none" || fail 'a missing trash directory is an error'
printf 'PASS a missing trash directory is fine\n'
