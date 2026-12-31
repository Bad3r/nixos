# shellcheck shell=bash
# _whatsappgo-launchers.nix sets the shell options, landrun, store_paths, xauth, linker,
# app, transfer and fonts.
# shellcheck disable=SC2154
rules=()
if [[ -e /etc/localtime ]]; then
	rules+=(--ro /etc/localtime)
fi
while read -r path; do
	rules+=(--ro "$path")
done <"$store_paths"
if test -S /run/whatsappgo-pulse; then
	rules+=(--unix /run/whatsappgo-pulse --env PULSE_SERVER=unix:/run/whatsappgo-pulse)
fi
case $1 in
wayland)
	rules+=(--env WAYLAND_SOCKET=0 --env QT_QPA_PLATFORM=wayland)
	;;
x11)
	[[ $2 =~ ^[0-9]+$ && $3 =~ ^(\.[0-9]+)?$ ]]
	cookies=/run/whatsappgo-ui/Xauthority
	(umask 077 && : >"$cookies")
	read -r cookie || true
	if [[ -n $cookie ]]; then
		# A socket-path display is number 0 to libxcb, so the entry matches any display.
		"$xauth" -q -f "$cookies" nmerge - <<<"ffff 0000  0000  $cookie"
	fi
	# Landrun's IPC scope refuses the abstract X socket with EPERM, and
	# libxcb falls back to the socket file only on ENOENT or ECONNREFUSED.
	socket=/tmp/.X11-unix/X$2
	# libxcb parses a socket path's screen suffix only from .1 to .9 onwards.
	screen=""
	if [[ -n $3 ]] && ((10#${3#.} > 0)); then
		screen=.$((10#${3#.}))
	fi
	rules+=(--unix "$socket" --env "DISPLAY=unix:$socket$screen" --env "XAUTHORITY=$cookies")
	rules+=(--env QT_QPA_PLATFORM=xcb --env QT_XCB_GL_INTEGRATION=none)
	;;
*)
	exit 64
	;;
esac
# QT_FORCE_STDERR_LOGGING: Qt otherwise logs to journald, whose socket Landrun blocks.
# QT_QPA_PLATFORMTHEME: the GTK and GNOME themes reach for the session bus and AT-SPI.
exec "$landrun" "${rules[@]}" \
	--rox "$linker" \
	--rox "$app/bin/whatsappgo" --rox "$app/bin/.whatsappgo-wrapped" \
	--ro /dev/urandom --rw /dev/null \
	--rw /var/lib/whatsappgo-ui --rw /var/cache/whatsappgo-ui \
	--rw /run/whatsappgo-ui --unix /run/whatsappgo-ui \
	--ro /var/cache/whatsappgo/media --rw "$transfer" \
	--unix /run/whatsappgo \
	--env HOME=/var/lib/whatsappgo-ui --env XDG_RUNTIME_DIR=/run/whatsappgo-ui \
	--env XDG_CACHE_HOME=/var/cache/whatsappgo-ui --env TMPDIR=/var/cache/whatsappgo-ui \
	--env "XDG_DATA_DIRS=$app/share" --env "FONTCONFIG_FILE=$fonts" \
	--env LANG=C.UTF-8 --env QT_QUICK_BACKEND=software \
	--env QT_QUICK_CONTROLS_STYLE=Fusion --env WHATSAPPGO_MANAGED=1 \
	--env WHATSAPPGO_DISABLE_PROFILE_MONITORS=1 \
	--env QT_FORCE_STDERR_LOGGING=1 --env QT_QPA_PLATFORMTHEME=generic \
	-- "$app/bin/whatsappgo"
