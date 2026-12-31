# shellcheck shell=bash
# mcp.nix sets the shell options, npx and package.
# shellcheck disable=SC2154

browser_executable=""
browser_flag=""

for candidate in google-chrome-stable google-chrome chromium chromium-browser; do
	if command -v "$candidate" >/dev/null 2>&1; then
		browser_executable="$(command -v "$candidate")"
		if [ "$candidate" = "google-chrome-stable" ] || [ "$candidate" = "google-chrome" ]; then
			browser_flag="--browser=chrome"
		fi
		break
	fi
done

if [ -z "$browser_executable" ]; then
	echo "playwright MCP: no supported browser in PATH (google-chrome-stable, google-chrome, chromium, chromium-browser)." >&2
	echo "playwright MCP: install one of those browsers to avoid browser_install downloads." >&2
	exit 1
fi

exec "$npx" \
	-y \
	"$package" \
	"--executable-path=$browser_executable" \
	${browser_flag:+$browser_flag} \
	"$@"
