# shellcheck shell=bash
# modules/agents/claude-code/checks.nix sets the paths of what this tests.
# shellcheck disable=SC2016,SC2154
set -euo pipefail
assert_env() {
	local label=$1 expected=$2 actual=$3
	if [ "$actual" != "$expected" ]; then
		printf 'FAIL (%s):\nexpected:\n%s\ngot:\n%s\n' "$label" "$expected" "$actual" >&2
		exit 1
	fi
}

# Telemetry stays off without the variable that blocks Remote Control.
got=$(env -i PATH="$PATH" "$claudeBin")
assert_env "fresh claude" $'TEAMMATE=/home/test/.local/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=1\nCODEMODE=true\nARGS=' "$got"

# Explicit empty CLAUDE_CODE_TEAMMATE_COMMAND is replaced.
got=$(env -i PATH="$PATH" CLAUDE_CODE_TEAMMATE_COMMAND="" "$claudeBin")
assert_env "empty teammate claude" $'TEAMMATE=/home/test/.local/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=1\nCODEMODE=true\nARGS=' "$got"

# Manual override is preserved.
got=$(env -i PATH="$PATH" CLAUDE_CODE_TEAMMATE_COMMAND=/custom/bin/claude "$claudeBin")
assert_env "custom override claude" $'TEAMMATE=/custom/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=1\nCODEMODE=true\nARGS=' "$got"

# The Nix-wrapped package behind the launcher.
got=$(env -i PATH="$PATH" "$nixWrappedClaudeBin")
assert_env "nix wrapped claude" $'TEAMMATE=/home/test/.local/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=1\nCODEMODE=true\nARGS=' "$got"

# Per-session observer flags and callerOverridable env overrides.
got=$(env -i PATH="$PATH" "$claudeBin" --no-observer -p hi)
assert_env "claude --no-observer" $'TEAMMATE=/home/test/.local/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=0\nCODEMODE=true\nARGS=-p hi' "$got"
got=$(env -i PATH="$PATH" "$nixWrappedClaudeBin" --no-observer -p hi)
assert_env "nix wrapped claude --no-observer" $'TEAMMATE=/home/test/.local/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=0\nCODEMODE=true\nARGS=-p hi' "$got"

got=$(env -i PATH="$PATH" CLAUDE_CODE_EXPERIMENTAL_OBSERVER_AGENTS=0 "$claudeBin" --observer)
assert_env "claude --observer overrides env" $'TEAMMATE=/home/test/.local/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=1\nCODEMODE=true\nARGS=' "$got"

got=$(env -i PATH="$PATH" CLAUDE_CODE_EXPERIMENTAL_OBSERVER_AGENTS=0 CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=0 "$claudeBin")
assert_env "callerOverridable external" $'TEAMMATE=/home/test/.local/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=0\nCODEMODE=0\nARGS=' "$got"
got=$(env -i PATH="$PATH" CLAUDE_CODE_EXPERIMENTAL_OBSERVER_AGENTS=0 CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=0 "$nixWrappedClaudeBin")
assert_env "callerOverridable nix wrapped" $'TEAMMATE=/home/test/.local/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=0\nCODEMODE=0\nARGS=' "$got"
got=$(env -i PATH="$PATH" CLAUDE_CODE_EXPERIMENTAL_OBSERVER_AGENTS=0 CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=0 "$bareNixWrappedBin")
assert_env "callerOverridable bare nix wrapped" $'TEAMMATE=<unset>\nNONESS=<unset>\nTELEM=1\nOBSERVER=0\nCODEMODE=0\nARGS=' "$got"

# With only settings.json's env, the shell still gets a session TMPDIR and,
# after Claude restores a PATH without the shim, the rm function.
got=$(env -i PATH="$PATH" CLAUDE_CODE_SESSION_ID=0123abcd \
	TMPDIR="$session_tmpdir" \
	"$session_shell" -c -l 'PATH=$1; printf "%s %s" "$TMPDIR" "$(type -t rm)"' sh "$coreutils_bin")
assert_env "settings env" "./scratch/sessions/0123abcd function" "$got"
[ -d ./scratch/sessions/0123abcd ]

# Without a session ID nothing creates the root, so the shell falls back.
got=$(env -i PATH="$PATH" TMPDIR=./unmounted "$session_shell" -c -l 'echo "$TMPDIR"')
assert_env "missing scratch root" /tmp "$got"

# Flag parsing stops at the first non-matching argument.
got=$(env -i PATH="$PATH" "$claudeBin" -- --no-observer)
assert_env "claude stops after --" $'TEAMMATE=/home/test/.local/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=1\nCODEMODE=true\nARGS=-- --no-observer' "$got"

echo "ok: claude-code launcher env contract" >"$out"
