# shellcheck shell=bash
# The Nix module sets the values.
# shellcheck disable=SC2154
set -euo pipefail

# Highlight the active profile.
active=()
case "$(powerprofilesctl get 2>/dev/null || true)" in
power-saver) active=(-a 0 -selected-row 0) ;;
balanced) active=(-a 1 -selected-row 1) ;;
performance) active=(-a 2 -selected-row 2) ;;
esac

chosen=$(printf 'Power Saver\0icon\x1f%s\nBalanced\0icon\x1f%s\nPerformance\0icon\x1f%s\n' \
	"$icon_power_saver" "$icon_balanced" "$icon_performance" |
	rofi -dmenu -i "${active[@]}" \
		-config "$HOME/.config/rofi/power-profiles.rasi" || true)

# Exit if nothing selected
[ -z "$chosen" ] && exit 0

# Extract profile name and apply
case "$chosen" in
*Power\ Saver*)
	powerprofilesctl set power-saver
	notify-send -i battery "Power Profile" "Switched to Power Saver mode"
	;;
*Balanced*)
	powerprofilesctl set balanced
	notify-send -i battery "Power Profile" "Switched to Balanced mode"
	;;
*Performance*)
	powerprofilesctl set "$performance_profile"
	notify-send -i battery "Power Profile" "Switched to Performance mode"
	;;
esac
