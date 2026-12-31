# shellcheck shell=bash
# _whatsappgo-launchers.nix sets the shell options, run_client, cat, transfer,
# transfer_mount and cli.
# shellcheck disable=SC2154

# Finish reading the terminal before sudo can prompt on the same tty.
input=()
if [[ -t 0 && ${!#} == - ]]; then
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
	else
		"$cat"
	fi
} | "${run_client[@]}" -p "WorkingDirectory=$transfer" -p "BindReadOnlyPaths=$transfer_mount:$transfer" -- "$cli"
