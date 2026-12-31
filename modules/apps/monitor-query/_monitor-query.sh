# shellcheck shell=bash
# monitor-query.sh: Query primary monitor via xrandr (X11)
# Exports: SCRATCHPAD_MONITOR_WIDTH, SCRATCHPAD_MONITOR_HEIGHT,
#          SCRATCHPAD_MONITOR_X, SCRATCHPAD_MONITOR_Y

query_primary_monitor() {
	local xrandr_output geometry='([0-9]+)x([0-9]+)\+([0-9]+)\+([0-9]+)'

	# Read all of it: xrandr dies when its reader stops at the first match.
	xrandr_output=$(xrandr --query)

	# "DP-1 connected primary 1920x1080+0+0", or else the first connected monitor.
	if ! [[ $xrandr_output =~ \ connected\ primary\ $geometry || $xrandr_output =~ \ connected\ $geometry ]]; then
		echo "Error: Could not detect primary monitor" >&2
		return 1
	fi

	export SCRATCHPAD_MONITOR_WIDTH=${BASH_REMATCH[1]}
	export SCRATCHPAD_MONITOR_HEIGHT=${BASH_REMATCH[2]}
	export SCRATCHPAD_MONITOR_X=${BASH_REMATCH[3]}
	export SCRATCHPAD_MONITOR_Y=${BASH_REMATCH[4]}
}
