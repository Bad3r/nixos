# shellcheck shell=bash
# _whatsappgo-launchers.nix sets the shell options, run_client, python, awk, xauth,
# owner_runtime, transfer, transfer_mount, gui, wayland, notifications and notify_path.
# shellcheck disable=SC2016,SC2154
connect=()
cookie=""
if [[ ${WAYLAND_DISPLAY:-} =~ ^wayland-[0-9]+$ ]]; then
	connect=("$python" -I "$wayland")
	session=(wayland)
elif [[ ${DISPLAY:-} =~ ^:([0-9]+)(\.[0-9]+)?$ ]]; then
	# Any X11 client can read other windows and inject input. Accepted until
	# the Wayland migration (#539).
	session=(x11 "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}")
	cookie=$("$xauth" nlist "$DISPLAY" | "$awk" 'NR == 1 { print $(NF - 3), $(NF - 2), $(NF - 1), $NF }')
else
	echo "WhatsAppGo requires a Wayland or local X11 session." >&2
	exit 1
fi
audio=()
if [[ -S "$owner_runtime/pulse/native" ]]; then
	audio=(-p "BindReadOnlyPaths=$owner_runtime/pulse/native:/run/whatsappgo-pulse")
fi
# The Wayland connector replaces stdin with the display socket.
"${connect[@]}" "${run_client[@]}" \
	"${audio[@]}" -p UMask=0077 -p "WorkingDirectory=$transfer" \
	-p 'ReadWritePaths=/run/whatsappgo-ui /var/lib/whatsappgo-ui /var/cache/whatsappgo-ui' \
	-p "BindPaths=$transfer_mount:$transfer" \
	-- "$gui" "${session[@]}" <<<"$cookie" | PATH=$notify_path "$python" -I "$notifications"
