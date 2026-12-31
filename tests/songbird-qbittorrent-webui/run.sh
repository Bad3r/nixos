# shellcheck shell=bash
# modules/hosts/songbird/qbittorrent-webui.nix sets the paths of the changed and
# the stock Web UI, the hooks test, the theme and the names of the icons.
# shellcheck disable=SC2013,SC2016,SC2154
test -e "$root"/private/scripts/index-hooks.js
expect() {
	grep -qF -- "$2" "$stock/$1" || {
		echo "$1 no longer contains: $2" >&2; exit 1
	}
}
expect scripts/client.js 'createAddTorrentWindow: createAddTorrentWindow'
expect scripts/client.js 'closeFrameWindow: closeFrameWindow'
expect scripts/client.js 'categoryMap: categoryMap'
expect scripts/client.js 'tagMap: tagMap'
expect scripts/client.js '"api/v2/sync/maindata"'
expect scripts/client.js 'const id = `${staticId}-${encodeURIComponent(source)}`;'
expect scripts/client.js 'windowId: id'
expect scripts/client.js '"addtorrent_metadata"'
expect scripts/addtorrent.js '"api/v2/torrents/fetchMetadata"'
expect addwebseeds.html 'encodeURIComponent'
node "$hooks_test"
# The theme overrides these and replaces the favicon in place.
for var in $(grep -o -- '--color-[a-z-]*:' "$theme" | sort -u); do
	expect css/style.css "$var"
done
expect index.html 'href="images/qbittorrent-tray.svg"'
expect index.html 'href="images/qbittorrent32.png"'
for image in "${icons[@]}" toolbox-divider; do
	test -e "$stock/images/$image.svg" || {
		echo "images/$image.svg is gone" >&2; exit 1
	}
done
touch "$out"
