# shellcheck shell=bash
# modules/agents/codex/checks.nix sets filter, title_prefix, title_request, codex_src and
# codex_version.
# shellcheck disable=SC2154
expect() {
	local got
	got=$(jq -r -f "$filter" <<<"$1")
	if [ "$got" != "$2" ]; then
		printf 'FAIL: %s\nexpected: %s\ngot: %s\n' "$1" "$2" "$got" >&2
		exit 1
	fi
}
grep -qF "$title_prefix" "$codex_src"/codex-rs/tui/src/app/thread_title.rs || {
	echo "FAIL: codex $codex_version thread_title.rs lacks the notify filter's title prefix" >&2
	exit 1
}
expect "$title_request" ""
expect '{"type":"agent-turn-complete","last-assistant-message":"a < b & c","cwd":"/w/<x>&y/"}' \
	"summary='Codex · <x>&y' body='a &lt; b &amp; c'"
expect '{"type":"agent-turn-complete","last-assistant-message":" \n","cwd":"/w/r"}' "summary='Codex · r' body='Turn complete'"
expect '{"type":"approval-requested","cwd":"/w/r"}' "summary='Codex' body='Event: approval-requested'"
long=$(printf '%0250d' 0 | tr 0 x)
clipped="${long:0:199}…"
expect "{\"type\":\"agent-turn-complete\",\"last-assistant-message\":\"$long\"}" "summary='Codex' body='$clipped'"
touch "$out"
