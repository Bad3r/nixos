# shellcheck shell=bash
# _flag-cache.nix sets endpoint.
# shellcheck disable=SC2154
binary=$(readlink -ev -- "$1")
switch=CLAUDE_CODE_GB_DISK_CACHE_WHEN_TELEMETRY_OFF
if [[ $(head -c 2 -- "$binary") != '#!' ]] && ! LC_ALL=C grep -qaF -- "$switch" "$binary"; then
	echo "claude-code-refresh-flags: this Claude Code no longer reads $switch, so cached flags are ignored" >&2
	exit 1
fi
version=$("$binary" --version)
version=${version%% *}

response=$(mktemp)
trap 'rm -f -- "$response"' EXIT
# A constant id keeps percentage rollouts from moving between refreshes.
jq -n --arg version "$version" '{
  attributes: {
    id: "anonymous",
    platform: "linux",
    userType: "external",
    appVersion: $version,
    entrypoint: "cli"
  },
  forcedVariations: {},
  forcedFeatures: [],
  url: ""
}' | curl --silent --show-error --fail --max-time 20 \
	--user-agent curl --header 'Content-Type: application/json' \
	--data-binary @- --output "$response" "$endpoint"
claude-code-merge-flags "$response"
