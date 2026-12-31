# shellcheck shell=bash
# 1drdp <file.rdp> - open a One Identity Safeguard RDP file in Remmina
# with the fixed 'sg' placeholder password injected so it does not prompt.
1drdp() {
	if [ "$#" -ne 1 ]; then
		printf 'usage: 1drdp <file.rdp>\n' >&2
		return 2
	fi
	if ! command -v remmina >/dev/null 2>&1; then
		printf '1drdp: remmina not found in PATH\n' >&2
		return 127
	fi
	if [ ! -r "$1" ]; then
		printf '1drdp: cannot read %s\n' "$1" >&2
		return 1
	fi
	# The copy holds the launch token. The subshell deletes it after Ctrl+C too.
	(
		_1drdp_tmp=""
		trap '[ -z "$_1drdp_tmp" ] || command rm -f -- "$_1drdp_tmp"' EXIT
		trap 'exit 130' INT TERM HUP
		_1drdp_tmp=$(mktemp --suffix=.rdp) || exit 1
		command cp -- "$1" "$_1drdp_tmp" || exit 1
		printf '\r\npassword:s:sg\r\n' >>"$_1drdp_tmp"
		remmina -c "$_1drdp_tmp"
	)
}
