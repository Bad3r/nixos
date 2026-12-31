# shellcheck shell=bash
# modules/agents/claude-code/checks.nix sets the paths of what this tests.
# shellcheck disable=SC2154
set -euo pipefail
export HOME=$PWD/home
export XDG_STATE_HOME=$PWD/state
mkdir -p "$HOME" "$XDG_STATE_HOME/kagi-search"
report="$XDG_STATE_HOME/kagi-search/claude-code-check.txt"

# Two-hop wrapper chain matching nixos.nix (makeShellWrapper + wrapProgram).
mk_chain() {
	local dir="$PWD/$1"
	shift
	mkdir -p "$dir/bin"
	{
		printf '#!%s\n' "$runtime_shell"
		printf '# %s\n' "$@"
		printf 'exit 0\n'
	} >"$dir/bin/.claude-wrapped"
	chmod 755 "$dir/bin/.claude-wrapped"
	makeShellWrapper "$dir/bin/.claude-wrapped" "$dir/bin/claude" --set HOP1 1
	wrapProgram "$dir/bin/claude" --set HOP2 1
}

# 1. All literals in hop 2: passes and clears a stale report.
mk_chain chained "${literals[@]}"
echo "stale" >"$report"
"$websearch_check" "$PWD/chained/bin/claude"
if [ -e "$report" ]; then
	echo "FAIL: chained wrapper failed or kept stale report:" >&2
	cat "$report" >&2
	exit 1
fi

# 2. Missing literal in hop 2: leaves a report naming it.
mk_chain missing "${literals[@]:0:2}"
"$websearch_check" "$PWD/missing/bin/claude" 2>/dev/null
if [ ! -f "$report" ] || [ "$(grep -F 'no longer contains:' "$report")" != "no longer contains: ${literals[2]}" ]; then
	echo "FAIL: missing literal in hop 2 was not reported as expected:" >&2
	cat "$report" >&2 || true
	exit 1
fi

# 3. Cyclic #! wrapper pair: terminates without hanging.
mkdir -p cyclic/bin
cat >cyclic/bin/a <<EOF
#!$runtime_shell
# $PWD/cyclic/bin/b
# ${literals[0]}
exit 0
EOF
cat >cyclic/bin/b <<EOF
#!$runtime_shell
# $PWD/cyclic/bin/a
# ${literals[1]}
# ${literals[2]}
exit 0
EOF
chmod 755 cyclic/bin/a cyclic/bin/b
rm -f -- "$report"
timeout 10 "$websearch_check" "$PWD/cyclic/bin/a"
if [ -e "$report" ]; then
	echo "FAIL: cyclic wrappers failed or left a report:" >&2
	cat "$report" >&2
	exit 1
fi

# 4. The user's settings.json does not reach the plugin tests.
mk_chain settings "${literals[@]}"
printf '#!%s\n' "$runtime_shell" >settings/bin/.claude-wrapped
cat >>settings/bin/.claude-wrapped <<'EOF'
if [ -e "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json" ]; then
  echo "read the user's settings.json"
  exit 1
fi
EOF
printf '# %s\n' "${literals[@]}" >>settings/bin/.claude-wrapped
mkdir -p "$HOME/.claude"
echo '{}' >"$HOME/.claude/settings.json"
rm -f -- "$report"
"$websearch_check" "$PWD/settings/bin/claude"
if [ -e "$report" ]; then
	echo "FAIL: the user's settings reached the plugin tests:" >&2
	cat "$report" >&2
	exit 1
fi

echo "ok: claude-code-websearch-check contract" >"$out"
