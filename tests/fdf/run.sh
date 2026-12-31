#!/usr/bin/env bash
set -euo pipefail

# Runs fdf with a stand-in for fzf that returns a chosen status and selection.
test_root="$(mktemp -d)"
trap 'rm -r "$test_root"' EXIT
cd "$test_root"
printf 'text\n' >note
printf '#!%s\nprintf "%%s\\n" "$@" >opened\n' "$(command -v bash)" >editor
chmod +x editor
export EDITOR="$test_root/editor"

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}

for case in '1 0' '130 0' '2 2' '127 127'; do
	read -r status expected <<<"$case"
	result=0
	FZF_STATUS=$status fdf || result=$?
	[[ $result == "$expected" ]] || fail "fzf's status $status became $result"
	[[ ! -e opened ]] || fail "fzf's status $status opened the editor"
done
printf 'ok: only no match and a cancelled search count as success\n'

FZF_OUTPUT='note\0001\0001\000text\n' fdf
[[ $(<opened) == $'+1\nnote' ]] || fail 'the selected match was not opened'
printf 'ok: the selected match opens in the editor\n'

EDITOR="$EDITOR -R" FZF_OUTPUT='note\0001\0001\000text\n' fdf
[[ $(<opened) == $'-R\n+1\nnote' ]] || fail 'the arguments in EDITOR were lost'
printf 'ok: EDITOR can hold arguments\n'
