# shellcheck shell=bash
# The single-quoted $names in the jq filters are jq variables.
# shellcheck disable=SC2016
response=$1
claude_json="$HOME/.claude.json"
base="$HOME/.claude/.nix-flag-base.json"

work=$(mktemp -d)
new_json=
new_base=
cleanup() {
	rm -rf -- "$work"
	if [ -n "$new_json" ]; then rm -f -- "$new_json"; fi
	if [ -n "$new_base" ]; then rm -f -- "$new_base"; fi
}
trap cleanup EXIT

mkdir -p "$HOME/.claude"
if [ -s "$base" ]; then cat -- "$base"; else printf '{}\n'; fi >"$work/base.json"
if ! jq -e --slurp 'length == 1 and (.[0] | type) == "object"' "$work/base.json" >/dev/null 2>&1; then
	echo "claude-code-merge-flags: $base is not a single JSON object; fix it, or delete it to reseed" >&2
	exit 1
fi

jq -e '
  .features
  | with_entries(
      select(.value | type == "object" and (has("value") or has("defaultValue")))
      | .value |= (if has("value") then .value else .defaultValue end)
    )
  | if length == 0 then error("no flags served") else . end
' "$response" >"$work/served.json"

new_json=$(mktemp "$claude_json.nix-XXXXXX")
if [ -s "$claude_json" ]; then cat -- "$claude_json"; else printf '{}\n'; fi |
	jq --slurp --slurpfile base "$work/base.json" --slurpfile served "$work/served.json" '
    if length == 1 and (.[0] | type) == "object" then .[0]
    else error("~/.claude.json is not a single JSON object") end
    | $base[0] as $base | $served[0] as $served
    | (.cachedGrowthBookFeatures // .cachedFeatureFlags // {}) as $cached
    | (
        $cached
        + ($served | with_entries(select(
            .key as $k
            | ($cached | has($k) | not) or (($base | has($k)) and $base[$k] != .value)
          )))
      ) as $merged
    | (now * 1000 | floor) as $at
    | . + {
        cachedFeatureFlags: $merged,
        cachedFeatureFlagsAt: $at,
        cachedGrowthBookFeatures: $merged,
        cachedGrowthBookFeaturesAt: $at
      }
  ' >"$new_json"

new_base=$(mktemp "$base.nix-XXXXXX")
jq -n --slurpfile base "$work/base.json" --slurpfile served "$work/served.json" \
	'$base[0] + $served[0]' >"$new_base"

mv -f -- "$new_json" "$claude_json"
new_json=
mv -f -- "$new_base" "$base"
new_base=

echo "Claude Code: $(jq length "$work/served.json") feature flags refreshed"
