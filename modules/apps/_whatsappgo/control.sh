# shellcheck shell=bash
# _whatsappgo-launchers.nix sets the shell options, run_client, cat, transfer,
# transfer_mount and cli.
# shellcheck disable=SC2154

# Succeeds when the client reads standard input: for "-", and for a send without
# a text or a file. Other commands must leave it alone: it may never end, or
# belong to the loop that calls this script.
reads_input() {
	local arg
	for arg; do
		case $arg in
		- | -text=- | --text=-) return 0 ;;
		esac
	done
	while (($#)) && [[ $1 != send ]]; do
		shift
	done
	(($#)) || return 1
	shift
	while [[ ${1:-} == -* ]]; do
		case $1 in
		-text | --text | -text=* | --text=* | -file | --file | -file=* | --file=*) return 1 ;;
		-voice | --voice | -no-preview | --no-preview | *=*) shift ;;
		*) shift 2 || return 1 ;;
		esac
	done
	(($# == 0))
}

# Finish reading the terminal before sudo can prompt on the same tty.
input=()
if [[ -t 0 ]] && reads_input "$@"; then
	printf 'Enter WhatsAppGo input, then press Ctrl-D on a new line before authenticating.\n' >&2
	mapfile input
fi
# Keep message text and recipients out of sudo and systemd unit logs.
{
	printf '%s\0' "$#"
	if (($#)); then
		printf '%s\0' "$@"
	fi
	if [[ -t 0 ]]; then
		printf '%s' "${input[@]}"
	elif reads_input "$@"; then
		"$cat"
	fi
} | "${run_client[@]}" -p "WorkingDirectory=$transfer" -p "BindReadOnlyPaths=$transfer_mount:$transfer" -- "$cli"
