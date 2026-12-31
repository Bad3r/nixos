# shellcheck shell=bash
# _gecko-mk-profile.nix sets dr_palette and dr_filter.
# shellcheck disable=SC2154
for dr_file in "$1"/*/browser-extension-data/addon@darkreader.org/storage.js; do
	if [ ! -f "$dr_file" ] || [ -L "$dr_file" ]; then
		continue
	fi
	dr_dir="${dr_file%/storage.js}"
	profile="${dr_dir%/browser-extension-data/*}"
	dr_lock="$(readlink "$profile/lock" 2>/dev/null || true)"
	if [ -n "$dr_lock" ] && kill -0 "${dr_lock##*+}" 2>/dev/null; then
		if [ -n "${DARKREADER_REPORT_OPEN:-}" ]; then
			echo "darkreader: ${profile##*/} is open (pid ${dr_lock##*+}); its colors refresh on the next launch" >&2
		fi
		continue
	fi
	dr_state="$2/${profile##*/}.json"
	dr_prev="$dr_palette"
	if [ -e "$dr_state" ]; then
		dr_prev="$dr_state"
	fi
	if ! dr_new="$(jq -c --slurpfile palette "$dr_palette" --slurpfile prev "$dr_prev" -f "$dr_filter" "$dr_file")"; then
		echo "darkreader: cannot apply palette colors to $dr_file (previous palette: $dr_prev); left unchanged" >&2
		continue
	fi
	if [ -n "${DARKREADER_DRY_RUN:-}" ]; then
		if [ -n "$dr_new" ]; then
			echo "darkreader: would refresh palette colors in $dr_file"
		fi
		continue
	fi
	if [ -n "$dr_new" ]; then
		if ! dr_tmp="$(mktemp "$dr_dir/.storage.js.XXXXXX")"; then
			echo "darkreader: no temp file in $dr_dir; palette colors left unchanged" >&2
			continue
		fi
		if ! { printf '%s\n' "$dr_new" >"$dr_tmp" && chmod 644 "$dr_tmp" && mv "$dr_tmp" "$dr_file"; }; then
			echo "darkreader: writing $dr_file failed; left unchanged" >&2
			rm -f "$dr_tmp"
			continue
		fi
	fi
	if cmp -s "$dr_palette" "$dr_state"; then
		continue
	fi
	if ! { mkdir -p "$2" && dr_tmp="$(mktemp "$2/.palette.json.XXXXXX")"; }; then
		echo "darkreader: no temp file in $2; palette state for $dr_file not recorded" >&2
		continue
	fi
	if ! { cp "$dr_palette" "$dr_tmp" && chmod 644 "$dr_tmp" && mv "$dr_tmp" "$dr_state"; }; then
		echo "darkreader: writing $dr_state failed; palette state for $dr_file not recorded" >&2
		rm -f "$dr_tmp"
	fi
done
