# shellcheck shell=bash
# modules/agents/claude-code/checks.nix sets the paths of what this tests.
# shellcheck disable=SC2016,SC2154
mkdir -p probe/bin
# Reproduce wrapping an existing shell launcher beside its hidden
# binary, which creates both shell hops and the collision suffix.
install -m 0755 "$hello" probe/bin/.hello-wrapped
makeShellWrapper "$PWD/probe/bin/.hello-wrapped" "$PWD/probe/bin/hello" \
	--inherit-argv0 --set CLAUDE_CODE_WRAPPER_PROBE 1
wrapProgram "$PWD/probe/bin/hello" --set CLAUDE_CODE_WRAPPER_PROBE 1
PROBE_OUTER="$PWD/probe/bin/hello"
PROBE_INNER="$PWD/probe/bin/.hello-wrapped_"
PROBE_TARGET="$PWD/probe/bin/.hello-wrapped"
makeShellWrapper "$PROBE_TARGET" "$PWD/probe/bin/no-argv0" \
	--set CLAUDE_CODE_WRAPPER_PROBE 1
for probeFile in "$PROBE_OUTER" "$PROBE_INNER" "$PWD/probe/bin/no-argv0"; do
	if [ ! -f "$probeFile" ]; then
		echo "makeWrapper did not create $probeFile" >&2
		exit 1
	fi
done
makeWrapper "$hello" "$PWD/probe/bin/interpreter" \
	--add-flags "$PWD/probe/bin/cli.js"
cp "$wrapper_test" wrapper-target.mjs
jq -r 'to_entries[] | "\(.key)\t\(.value)"' <<<"$wrapper_paths" |
	while IFS=$'\t' read -r name path; do
		jq -n --arg name "$name" --rawfile text "$path" '{($name): $text}'
	done >wrappers.json
jq -n \
	--rawfile patch "$shell_wrapper_patch" \
	--slurpfile wrappers wrappers.json \
	--rawfile outer "$PROBE_OUTER" \
	--rawfile inner "$PROBE_INNER" \
	--rawfile noArgv0 "$PWD/probe/bin/no-argv0" \
	--rawfile interpreter "$PWD/probe/bin/interpreter" \
	--arg outerTarget "$PROBE_INNER" \
	--arg innerTarget "$PROBE_TARGET" \
	'$ARGS.named | .wrappers |= add' >wrapper-target.json
node wrapper-target.mjs
echo "ok: Claude wrapper and shell-wrapper.patch contracts" >"$out"
