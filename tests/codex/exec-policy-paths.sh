# shellcheck shell=bash
# modules/agents/codex/checks.nix sets rules.
# shellcheck disable=SC2154
export HOME="$TMPDIR/home" CODEX_HOME="$TMPDIR/home"
mkdir -p "$HOME"
decision() {
	codex execpolicy check --resolve-host-executables --rules "$rules" "$@" |
		jq -r '.decision // "none"'
}
names=$(sed -nE 's/^prefix_rule\(pattern=\["([^"/]+)"\], decision="allow".*/\1/p' "$rules")
grep -qx cat <<<"$names" || {
	echo "FAIL: found no allow rule for cat" >&2; exit 1
}
for name in $names; do
	if [ "$(decision "$name" x)" != allow ]; then
		echo "FAIL: $name is not allowed" >&2
		exit 1
	fi
	if [ "$(decision "/data/projects/$name" x)" != none ]; then
		echo "FAIL: /data/projects/$name runs outside the sandbox" >&2
		exit 1
	fi
done
for path in /run/current-system/sw/bin/cat /etc/profiles/per-user/codex-config-check/bin/eza; do
	[ "$(decision "$path" x)" = allow ] || {
		echo "FAIL: $path is not allowed" >&2
		exit 1
	}
done
touch "$out"
