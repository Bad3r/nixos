# shellcheck shell=bash
# _whatsappgo-launchers.nix sets the shell options, run_client, cat, transfer,
# transfer_mount and cli.
# shellcheck disable=SC2154

# Succeeds when the client reads standard input: for `call METHOD -`, and for a
# send with a recipient whose text is "-" or missing. Other commands must leave it alone: it may
# never end, or belong to the loop that calls this script.
reads_input() {
	local command text='' file='' to=''
	while [[ ${1:-} == -?* ]]; do
		case $1 in
		--)
			shift
			break
			;;
		-pretty | --pretty | *=*) shift ;;
		*) shift 2 || return 1 ;;
		esac
	done
	(($#)) || return 1
	command=$1
	shift
	case $command in
	call) [[ ${2:-} == - ]] ;;
	send)
		while [[ ${1:-} == -?* ]]; do
			case $1 in
			--)
				shift
				break
				;;
			-file=* | --file=*)
				file=${1#*=}
				shift
				;;
			-file | --file)
				file=${2:-}
				shift 2 || return 1
				;;
			-to=* | --to=*)
				to=${1#*=}
				shift
				;;
			-to | --to)
				to=${2:-}
				shift 2 || return 1
				;;
			-text=* | --text=*)
				text=${1#*=}
				shift
				;;
			-text | --text)
				text=${2:-}
				shift 2 || return 1
				;;
			-voice | --voice | -no-preview | --no-preview | *=*) shift ;;
			*) shift 2 || return 1 ;;
			esac
		done
		text+=$*
		[[ $to == *[![:space:]]* && -z $file && (-z $text || $text == -) ]]
		;;
	*) return 1 ;;
	esac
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
