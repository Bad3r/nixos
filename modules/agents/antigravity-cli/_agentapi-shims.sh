# shellcheck shell=bash
# Points the bin/agentapi of each app data directory at an installed binary
# (_activation.nix).
# Arguments: APP_DIR TARGET pairs. A missing APP_DIR is skipped, so the
# shim is only written where the app already keeps its data.
if [ $(($# % 2)) -ne 0 ]; then
	echo "usage: antigravity-agentapi-shims [APP_DIR TARGET]..." >&2
	exit 2
fi
while [ "$#" -gt 0 ]; do
	app_dir=$1
	target=$2
	shift 2
	[ -d "$app_dir" ] || continue
	shim="$app_dir/bin/agentapi"
	case $target in
	*[\"\$\`\\]* | "")
		echo "antigravity-agentapi-shims: refusing target '$target'" >&2
		exit 1
		;;
	esac
	if [ ! -x "$target" ]; then
		echo "warning: antigravity-agentapi-shims: $target is not executable; leaving $shim unchanged" >&2
		continue
	fi
	mkdir -p -- "$app_dir/bin"
	tmp=$(mktemp "$app_dir/bin/.agentapi.XXXXXX")
	printf '#!/bin/sh\nexec "%s" agentapi "$@"\n' "$target" >"$tmp"
	chmod 0755 -- "$tmp"
	if [ -f "$shim" ] && [ ! -L "$shim" ] && cmp -s -- "$tmp" "$shim"; then
		rm -f -- "$tmp"
		continue
	fi
	mv -f -- "$tmp" "$shim"
	echo "Antigravity: $shim -> $target"
done
