# shellcheck shell=bash
# modules/agents/codex/checks.nix sets bash_wrapper and rules.
# shellcheck disable=SC2154
export HOME="$TMPDIR/home" CODEX_HOME="$TMPDIR/home"
mkdir -p "$HOME" data/projects/repo data/other
[ "$PWD" = /build ] || {
	echo "FAIL: built in $PWD, not /build" >&2; exit 1
}
fail() {
	echo "FAIL: $1" >&2; exit 1
}
run() { "$bash_wrapper" -c "$1" 2>>err; }

ln -s /build/data link
# Through this link, data/deep/../projects is another folder to the kernel.
mkdir -p elsewhere/deep elsewhere/projects
ln -s /build/elsewhere/deep data/deep
for name in rm rip; do
	for operand in data/projects /build/data/projects/ data/other/../projects data/deep/../projects link/projects data; do
		if run "$name -rf $operand"; then fail "$name moved $operand"; fi
		[ -d data/projects/repo ] || fail "$name moved $operand and reported an error"
	done
	mkdir -p data/projects/old
	run "$name -rf data/projects/old" || fail "$name refused a folder below"
	[ ! -e data/projects/old ] || fail "$name left a folder below"
done
ln -s /build/data/projects to-projects
run "rip to-projects" || fail "rip refused a link"
[ ! -L to-projects ] && [ -d data/projects ] || fail "rip followed a link"

for option in -u --unbury --graveyard --graveyard=x --empty-trash -s; do
	# rip itself also fails on all of these but --graveyard=x, with status 1.
	status=0
	run "rip $option data/other" || status=$?
	[ "$status" -eq 2 ] || fail "rip did not refuse $option (exit status $status)"
	[ -d data/other ] || fail "rip $option moved the operand"
done

decision() {
	codex execpolicy check --resolve-host-executables --rules "$rules" "$@" | jq -r '.decision // "none"'
}
[ "$(decision rip x)" = allow ] || fail "rip is not allowed"
for path in /build/data/projects/rip /run/current-system/sw/bin/rip; do
	[ "$(decision "$path" x)" = none ] || fail "$path runs outside the sandbox"
done
touch "$out"
