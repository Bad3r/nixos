# shellcheck shell=bash
# Checks in bash and zsh that cpc returns the status of the command, and that it
# still copies the output after Ctrl+C. The argument is the path of _cpc.sh.
set -euo pipefail

export CLIPBOARD_FILE=$PWD/clipboard TMPDIR=$PWD/tmp
mkdir -p "$TMPDIR"
{
	printf '#!%s\n' "$BASH"
	# shellcheck disable=SC2016
	printf 'cat >"$CLIPBOARD_FILE"\n'
} >xsel
chmod +x xsel

fail() {
	printf '%s: %s\n' "$shell" "$1" >&2
	exit 1
}

for shell in bash zsh; do
	printf '_cpc_xsel=%q\nsource %q\n' "$PWD/xsel" "$1" >init.sh

	printf 'source ./init.sh\ncpc sh -c "echo output; exit 42"\n' >status.sh
	rc=0
	"$shell" status.sh >/dev/null || rc=$?
	[ "$rc" -eq 42 ] || fail "expected 42, got $rc"
	grep -qxF output "$CLIPBOARD_FILE" || fail 'the output is not in the clipboard'

	printf 'source ./init.sh\ncpc sh -c "echo before the interrupt; exec sleep 30"\n' >interrupt.sh
	: >"$CLIPBOARD_FILE"
	: >shown
	set -m
	"$shell" interrupt.sh >shown &
	set +m
	for _ in $(seq 100); do
		if grep -q 'before the interrupt' shown; then break; fi
		sleep 0.1
	done
	# Ctrl+C reaches the whole process group.
	kill -INT -- "-$!"
	rc=0
	wait "$!" || rc=$?
	[ "$rc" -eq 130 ] || fail "expected 130 after an interrupt, got $rc"
	grep -qxF 'before the interrupt' "$CLIPBOARD_FILE" || fail 'an interrupt left the clipboard as it was'
	[ -z "$(ls -A "$TMPDIR")" ] || fail 'temporary files are left'
done
