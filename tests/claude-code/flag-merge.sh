# shellcheck shell=bash
# modules/agents/claude-code/checks.nix sets the paths of what this tests.
# shellcheck disable=SC2154
merge() { "$merge_flags" "$1"; }
check() {
	local actual
	actual=$(jq -cS "$1" "$HOME/.claude.json")
	if [ "$actual" != "$2" ]; then
		echo "FAIL: $1: expected $2, got $actual" >&2
		exit 1
	fi
}

export HOME=$PWD/live
mkdir -p "$HOME"
install -m 600 "$live" "$HOME/.claude.json"

# The first refresh adds flags and overrides none.
merge "$first"
check .cachedGrowthBookFeatures '{"account":true,"config":{"limit":1},"flaky":false,"fresh":true,"localOnly":"x"}'
check .numStartups 7
check '.cachedFeatureFlags == .cachedGrowthBookFeatures' true
check '.cachedFeatureFlagsAt == .cachedGrowthBookFeaturesAt' true

# Later refreshes apply upstream changes, and keep the account value
# of a flag whose anonymous value did not move or was not served.
merge "$second"
check .cachedGrowthBookFeatures '{"account":true,"config":{"limit":2},"flaky":false,"fresh":false,"localOnly":"x","nullable":null}'
[ "$(stat -c %a "$HOME/.claude.json")" = 600 ]

# A flag served again after an omission keeps its account value too.
merge "$first"
check .cachedGrowthBookFeatures '{"account":true,"config":{"limit":1},"flaky":false,"fresh":true,"localOnly":"x","nullable":null}'

# Empty and non-flag answers leave both files alone.
cp "$HOME/.claude.json" before.json
cp "$HOME/.claude/.nix-flag-base.json" before-base.json
echo '{"features":{}}' >empty.json
echo '<html>' >html.json
for bad in empty html; do
	if merge "$bad.json" 2>/dev/null; then
		echo "FAIL: accepted $bad.json" >&2
		exit 1
	fi
	cmp before.json "$HOME/.claude.json"
	cmp before-base.json "$HOME/.claude/.nix-flag-base.json"
done

# A base record that is not a single JSON object leaves both files alone.
for bad in '{}{}' '[]' '{'; do
	printf '%s' "$bad" >"$HOME/.claude/.nix-flag-base.json"
	cp "$HOME/.claude/.nix-flag-base.json" bad-base.json
	if merge "$first" 2>bad-base.err; then
		echo "FAIL: accepted bad base record: $bad" >&2
		exit 1
	fi
	grep -qF 'fix it, or delete it to reseed' bad-base.err
	cmp before.json "$HOME/.claude.json"
	cmp bad-base.json "$HOME/.claude/.nix-flag-base.json"
done
cp before-base.json "$HOME/.claude/.nix-flag-base.json"

# A machine without a cache takes the served flags as they are.
export HOME=$PWD/fresh
mkdir -p "$HOME"
merge "$first"
check .cachedGrowthBookFeatures '{"account":false,"config":{"limit":1},"flaky":true,"fresh":true}'

# A binary that no longer reads the cache switch is refused before any
# request, also behind stacked wrappers. One that reads it passes this check
# and fails later, on its version.
switch=CLAUDE_CODE_GB_DISK_CACHE_WHEN_TELEMETRY_OFF
wrap() {
	# shellcheck disable=SC2016
	printf '#! /bin/sh -e\nexport X=%s\nexec -a "$0" "%s"  "$@" \n' "$switch" "$PWD/$1" >"$2"
	chmod +x "$2"
}
printf '\177ELF' >old-claude
printf '\177ELF%s' "$switch" >new-claude
chmod +x old-claude new-claude
for age in old new; do
	wrap "$age-claude" "$age-inner"
	wrap "$age-inner" "$age-outer"
done
for age in old new; do
	for file in "$age-claude" "$age-outer"; do
		if "$refresh_flags" "./$file" 2>refresh.err; then
			echo "FAIL: refresh accepted $file" >&2
			exit 1
		fi
		refused=new
		if grep -qF "no longer reads $switch" refresh.err; then refused=old; fi
		if [ "$refused" != "$age" ]; then
			echo "FAIL: wrong answer about the cache switch for $file" >&2
			cat refresh.err >&2
			exit 1
		fi
	done
done
touch "$out"
