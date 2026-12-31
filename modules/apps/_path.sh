# shellcheck shell=bash
# The Nix module sets _path_realpath and _path_xsel. zsh also reads this file.
# shellcheck disable=SC2154
# path: print realpath output and copy a comma-delimited version to
# the X CLIPBOARD selection via xsel.
path() {
	if [ "$#" -eq 0 ]; then
		printf 'path: usage: path <path> [path...]\n' >&2
		return 64
	fi

	local resolved_paths
	resolved_paths=$("$_path_realpath" -- "$@")
	local realpath_rc=$?

	if [ -n "$resolved_paths" ]; then
		printf '%s\n' "$resolved_paths"
	fi

	if [ "$realpath_rc" -ne 0 ]; then
		return "$realpath_rc"
	fi

	local clipboard_payload
	clipboard_payload="${resolved_paths//$'\n'/, }"

	printf '%s' "$clipboard_payload" | "$_path_xsel" --clipboard --input
	local xsel_rc=$?
	if [ "$xsel_rc" -ne 0 ]; then
		printf 'path: xsel exited %s; clipboard not updated\n' \
			"$xsel_rc" >&2
		return "$xsel_rc"
	fi
}
