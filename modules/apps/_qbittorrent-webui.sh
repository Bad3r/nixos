# shellcheck shell=bash
# url and staging are prepended by qbittorrent-webui.nix.
# shellcheck disable=SC2154

# A launcher-invoked handler has no terminal, so the notification is
# the only feedback; a missing session bus is logged, not fatal.
notify() {
	notify-send "$@" || echo "notify-send failed: $*" >&2
}

if [ "$#" -eq 0 ]; then
	xdg-open "$url" && exit 0
	notify -u critical "qBittorrent" "Failed to open the Web UI at $url"
	exit 1
fi

# qBittorrent reads the file itself, so it gets a copy the service can
# read, under a random name that needs no escaping in a file:// URL.
stage() {
	local staged
	staged=$(mktemp --tmpdir="$staging" XXXXXXXXXX.torrent) || return 1
	if cp -- "$1" "$staged" && chmod 0640 "$staged"; then
		printf '%s\n' "$staged"
	else
		rm -f -- "$staged"
		return 1
	fi
}

sources=()
status=0
for item in "$@"; do
	case "$item" in
	# The Web UI's fetchMetadata takes a remote URL directly; only a
	# local path needs staging.
	magnet:* | http://* | https://*)
		sources+=("$item")
		;;
	*)
		path=$item
		case "$path" in
		file://*)
			path=${path#file://}
			# RFC 8089 allows an explicit "localhost" authority;
			# strip it so what remains is the absolute path.
			case "$path" in
			localhost/*) path=${path#localhost} ;;
			esac
			# Backslashes are doubled first so printf %b keeps a
			# literal backslash in the path instead of reading it as
			# the start of an escape sequence.
			path=${path//\\/\\\\}
			path=$(printf '%b' "${path//%/\\x}")
			;;
		esac
		if staged=$(stage "$path"); then
			sources+=("file://$staged")
		else
			notify -u critical "qBittorrent" "Failed to stage $(basename -- "$path") in $staging"
			status=1
		fi
		;;
	esac
done

# The Web UI URI-decodes the fragment and takes one link per line.
# jq and xdg-open share one guard: under errexit, a failure nested
# in xdg-open's argument (the command substitution) would otherwise
# abort the script silently, past both notify and exit "$status".
if [ "${#sources[@]}" -gt 0 ]; then
	if fragment=$(jq -rn '$ARGS.positional | join("\n") | @uri' --args "${sources[@]}") &&
		xdg-open "$url/#download=$fragment"; then
		:
	else
		notify -u critical "qBittorrent" "Failed to open the Web UI at $url"
		status=1
	fi
fi
exit "$status"
