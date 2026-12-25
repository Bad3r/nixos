#!/usr/bin/env bash
set -euo pipefail

# Runs the expiry script against a trash filled by the real trash-cli.
test_root=$(mktemp -d)
trap 'chmod -R u+w "$test_root"; rm -r "$test_root"' EXIT
export HOME="$test_root/home"
trash="$HOME/.local/share/Trash"
mkdir -p "$HOME/work"
cd "$HOME/work"

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

for name in recent expired read-only .hidden; do
	mkdir -p "$name/src"
	echo content >"$name/src/file"
	touch -d '40 days ago' "$name/src/file"
done
chmod a-w read-only/src
trash-put recent expired read-only .hidden
for name in expired read-only .hidden; do
	sed -i "s/^DeletionDate=.*/DeletionDate=$(date -d '11 days ago' +%FT%T)/" "$trash/info/$name.trashinfo"
done

rip-expire-trash "$trash" >"$test_root/output" 2>&1 || fail "exit $?: $(<"$test_root/output")"

[[ $(<"$trash/files/recent/src/file") == content ]] || fail 'a recently trashed directory lost its old file'
[[ -e $trash/info/recent.trashinfo ]] || fail 'a recently trashed directory cannot be restored'
printf 'PASS a recently trashed directory keeps its old files\n'

[[ $(ls -A "$trash/files") == recent ]] || fail "expired entries are left: $(ls -A "$trash/files")"
printf 'PASS expired entries are deleted, read-only ones too\n'

rip-expire-trash "$test_root/none" || fail 'a missing trash directory is an error'
printf 'PASS a missing trash directory is fine\n'
