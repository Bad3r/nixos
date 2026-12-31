# shellcheck shell=bash
# mcp.nix sets the shell options, npx and package.
# shellcheck disable=SC2154
export CHROME_DEVTOOLS_MCP_NO_USAGE_STATISTICS=1
export CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS=1
export NPM_CONFIG_UPDATE_NOTIFIER=false

for arg in "$@"; do
	if [ "$arg" = "--" ]; then
		echo "chrome-devtools MCP: standalone -- would disable mandatory privacy options." >&2
		exit 2
	fi
done

browser_executable=""

for candidate in google-chrome-stable google-chrome chromium chromium-browser; do
	if command -v "$candidate" >/dev/null 2>&1; then
		browser_executable="$(command -v "$candidate")"
		break
	fi
done

if [ -z "$browser_executable" ]; then
	echo "chrome-devtools MCP: no supported browser in PATH (google-chrome-stable, google-chrome, chromium, chromium-browser)." >&2
	echo "chrome-devtools MCP: install one of those browsers or use --browserUrl/--wsEndpoint to attach to an existing debug session." >&2
	exit 1
fi

exec "$npx" \
	-y \
	"$package" \
	"--executablePath=$browser_executable" \
	"$@" \
	--no-usage-statistics \
	--no-performance-crux
