#!/usr/bin/env bash
set -euo pipefail

# Runs spwn with stand-ins for systemd, because the sandbox has no user manager.
test_root=$(mktemp -d)
trap 'rm -r "$test_root"' EXIT
mkdir "$test_root/systemd"
cat >"$test_root/systemd/systemd-run" <<EOF
#!$(command -v bash)
printf '%s\n' "PATH=\$PATH" "\$@" >"$test_root/call"
EOF
cat >"$test_root/systemd/systemd-escape" <<EOF
#!$(command -v bash)
printf '%s\n' "\${2//-/\\\\x2d}"
EOF
chmod +x "$test_root/systemd/"*
sed "s|^systemd_bin=.*|systemd_bin=$test_root/systemd|" "$(command -v spwn)" >"$test_root/spwn"
grep -Fxq "systemd_bin=$test_root/systemd" "$test_root/spwn"

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	cat "$test_root/call" >&2
	exit 1
}

bash "$test_root/spwn" /some/my-tool --flag 'two words'
mapfile -t call <"$test_root/call"
[[ ${call[0]} == "PATH=$PATH" ]] || fail 'the command does not get the PATH of the caller'
[[ ${call[-3]} == /some/my-tool && ${call[-2]} == --flag && ${call[-1]} == 'two words' ]] || fail 'the command changed'
grep -Fxq -- --scope "$test_root/call" || fail 'no scope was started'
grep -Exq 'spwn-my\\x2dtool-[0-9a-f-]{36}' "$test_root/call" || fail 'wrong unit name'
printf 'PASS a command in the foreground gets the PATH of the caller\n'

unit=$(bash "$test_root/spwn" -d my-tool)
[[ $unit =~ ^spwn-my\\x2dtool-[0-9a-f-]{36}\.service$ ]] || fail "wrong unit name: $unit"
grep -Fxq "PATH=$PATH" "$test_root/call" || fail 'systemd-run does not look for the command in the PATH of the caller'
grep -Fxq -- --setenv=PATH "$test_root/call" || fail 'a detached command does not get the PATH of the caller'
printf 'PASS a detached command gets the PATH of the caller\n'

printf 'PATH=/nowhere\n. %q --help\n' "$test_root/spwn" >"$test_root/help"
[[ $("$BASH" "$test_root/help") == *Usage:* ]] || fail 'the help needs a command from PATH'
printf 'PASS the help needs nothing from PATH\n'
