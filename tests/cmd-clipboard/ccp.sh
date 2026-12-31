# shellcheck shell=bash
# Runs in bash and in zsh. run.sh sets ccp_script, shell_bin and CLIPBOARD_FILE.
# shellcheck disable=SC1090,SC2016,SC2154
set -u
if [ "$shell_bin" = zsh ]; then
	setopt NO_CLOBBER
fi
# Zsh puts aliases into the text of a trap.
alias rm=false
source "$ccp_script"

ccp printf 'ok\n' >"out-$shell_bin.txt"
rc=$?
[ "$rc" -eq 0 ] || {
	echo "$shell_bin: expected 0, got $rc" >&2; exit 1
}
grep -qxF 'ok' "$CLIPBOARD_FILE" || {
	echo "$shell_bin: missing ok in clipboard" >&2; exit 1
}
grep -qF '$ printf ok' "$CLIPBOARD_FILE" || {
	echo "$shell_bin: missing command line in clipboard" >&2; exit 1
}

ccp emit-and-fail >"fail-$shell_bin.txt"
rc=$?
[ "$rc" -eq 42 ] || {
	echo "$shell_bin: expected 42, got $rc" >&2; exit 1
}
grep -qxF 'stdout-line' "$CLIPBOARD_FILE" || {
	echo "$shell_bin: missing stdout in clipboard" >&2; exit 1
}
grep -qxF 'stderr-line' "$CLIPBOARD_FILE" || {
	echo "$shell_bin: missing stderr in clipboard" >&2; exit 1
}

SECONDS=0
ccp seq 200000 | head -n 1 >/dev/null
[ "$SECONDS" -lt 20 ] || {
	echo "$shell_bin: ccp hangs when its reader stops early" >&2; exit 1
}
grep -qxF '$ seq 200000' "$CLIPBOARD_FILE" || {
	echo "$shell_bin: a closed reader left the clipboard as it was" >&2; exit 1
}

XSEL_FAIL=1 ccp true 2>"xsel-$shell_bin.err"
rc=$?
[ "$rc" -eq 1 ] || {
	echo "$shell_bin: expected 1 on xsel failure, got $rc" >&2; exit 1
}
rc=0
ccp exit 42 || rc=$?
[ "$rc" -eq 42 ] || exit 1
wrapped_pipeline() { false | true; }
ccp wrapped_pipeline || exit 1
set -o pipefail
rc=0
ccp exec emit-and-fail || rc=$?
[ "$rc" -eq 42 ] || exit 1
rc=0
XSEL_FAIL=1 ccp exit 42 || rc=$?
[ "$rc" -eq 1 ] || exit 1
