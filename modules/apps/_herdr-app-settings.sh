# shellcheck shell=bash
# herdr-app.nix sets managed_settings and theme_name.
# shellcheck disable=SC2154
dir=$1
settings=$dir/settings.json
failed=0

# Applies jq's output to $1's resolved target, keeping its mode. A
# concurrent write by the app makes the next attempt start over.
rewrite() {
	local target snapshot tmp attempt
	target=$(realpath -m -- "$1") || return 1
	shift
	for attempt in 1 2 3; do
		snapshot=$(mktemp "$target.XXXXXX") || return 1
		if ! tmp=$(mktemp "$target.XXXXXX"); then
			rm -f -- "$snapshot"
			return 1
		fi
		if ! cp -- "$target" "$snapshot" ||
			! jq "$@" "$snapshot" >"$tmp" ||
			! chmod --reference="$target" -- "$tmp"; then
			rm -f -- "$snapshot" "$tmp"
			return 1
		fi
		if cmp -s -- "$snapshot" "$target"; then
			rm -f -- "$snapshot"
			mv -f -- "$tmp" "$target" || return 1
			return 0
		fi
		rm -f -- "$snapshot" "$tmp"
		echo "herdr-app: $target changed during attempt $attempt; retrying" >&2
	done
	echo "herdr-app: $target kept changing; left as is" >&2
	return 1
}

mkdir -p "$dir"
if [ -e "$settings" ]; then
	if [ ! -r "$settings" ]; then
		echo "herdr-app: cannot read $settings" >&2
		exit 1
	fi
	if ! jq -e 'type == "object"' "$settings" >/dev/null 2>&1; then
		stamp=$(date +%Y%m%dT%H%M%S)
		backup=$settings.$stamp.hm.bk
		n=0
		while [ -e "$backup" ] || [ -L "$backup" ]; do
			n=$((n + 1))
			backup=$settings.$stamp-$n.hm.bk
		done
		echo "herdr-app: $settings is not a JSON object; moving it to $backup" >&2
		mv -T -- "$settings" "$backup"
	fi
fi

# Creating the file also skips the app's first-start zoom, whose write
# would drop the managed keys.
if [ ! -e "$settings" ]; then
	install -m 644 "$managed_settings" "$settings"
elif ! jq -e --slurpfile managed "$managed_settings" \
	'. as $s | $managed[0] | to_entries | all(.value == $s[.key])' "$settings" >/dev/null; then
	# shellcheck disable=SC2016
	rewrite "$settings" --slurpfile managed "$managed_settings" '. + $managed[0]' || failed=1
fi

# A theme picked in the app is saved per layout and wins over settings.json.
picked=()
for state in "$dir"/layouts/.state/*.json; do
	[ -f "$state" ] || continue
	if jq -e 'type == "object" and has("theme")' "$state" >/dev/null 2>&1; then
		if rewrite "$state" 'del(.theme)'; then
			picked+=("$(basename "$state" .json)")
		else
			failed=1
		fi
	fi
done

# An open window keeps the pick of its shown layout in memory and saves
# it again, so it gets the managed theme through its control socket.
if [ "${#picked[@]}" -gt 0 ] && [ -S "$dir/herdr-app.sock" ]; then
	export HERDR_APP_HOME=$dir
	if ! status=$(timeout 40 herdr-app status 2>/dev/null); then
		echo "herdr-app: no answer from the open window; restart Herdr if it still shows a picked theme" >&2
		exit "$failed"
	fi
	shown=$(jq -r '.layout // empty' <<<"$status")
	for name in "${picked[@]}"; do
		if [ "$name" = "$shown" ] &&
			! timeout 40 herdr-app 'do' app.theme --name "$theme_name" >/dev/null; then
			echo "herdr-app: the open window kept its picked theme; restart Herdr to use $theme_name" >&2
		fi
	done
fi
exit "$failed"
