# shellcheck shell=bash
# mcp.nix sets the shell options, npx, package, geckodriver and browser.
# shellcheck disable=SC2154

# The privileged, prefs, and bidi modules need this in Firefox's own environment.
export MOZ_REMOTE_ALLOW_SYSTEM_ACCESS=1
export MOZ_CRASHREPORTER_DISABLE=1
export SE_AVOID_STATS=true
export DO_NOT_TRACK=1
export NPM_CONFIG_UPDATE_NOTIFIER=false

# The server searches PATH for geckodriver before it downloads a binary.
export PATH="$geckodriver:$PATH"

exec "$npx" \
	-y \
	"$package" \
	"--firefox-path=$browser" \
	"$@"
