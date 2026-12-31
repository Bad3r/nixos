# shellcheck shell=bash
# The Nix module sets the values.
# shellcheck disable=SC2154
set -euo pipefail

chosen=$(printf '%s\0icon\x1f%s\n' \
	Lock "$icon_lock" \
	Logout "$icon_logout" \
	Suspend "$icon_suspend" \
	Hibernate "$icon_hibernate" \
	Reboot "$icon_reboot" \
	Shutdown "$icon_shutdown" \
	Cancel "$icon_cancel" |
	rofi -dmenu -i -config "$HOME/.config/rofi/powermenu.rasi" || true)

case "$chosen" in
Lock) loginctl lock-session ;;
Logout) i3-msg exit ;;
Suspend) systemctl suspend ;;
Hibernate) systemctl hibernate ;;
Reboot) systemctl reboot ;;
Shutdown) systemctl poweroff ;;
esac
