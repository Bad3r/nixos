set -euo pipefail

exec 9>"${XDG_RUNTIME_DIR:-/tmp}/toggle-raindrop.lock"
flock -n 9 || exit 0

eval "$(scratchpad-geometry)"

raindrop_mark="Raindrop"
raindrop_class_pattern="^raindrop$"
raindrop_criteria='[class="(?i)^raindrop$"]'

raindrop_window_exists() {
  i3-msg -t get_tree \
    | jq -e --arg pattern "${raindrop_class_pattern}" \
      '.. | objects | select((.window_properties?.class? // "") | test($pattern; "i"))' \
    >/dev/null
}

scratchpad_marked() {
  i3-msg -t get_marks \
    | jq -e --arg mark "${raindrop_mark}" 'index($mark) != null' \
    >/dev/null
}

if ! raindrop_window_exists; then
  notify-send "Raindrop" "Starting Raindrop..." || echo "notify-send failed; starting Raindrop anyway" >&2
  raindrop 9>&- &
  launch_pid=$!

  for _ in $(seq 1 150); do
    if raindrop_window_exists; then
      break
    fi
    # A launcher that hands over to an existing instance exits with 0.
    kill -0 "${launch_pid}" 2>/dev/null || wait "${launch_pid}" || break
    sleep 0.2
  done
fi

if ! raindrop_window_exists; then
  echo "Failed to detect Raindrop window" >&2
  exit 1
fi

if ! scratchpad_marked; then
  i3-msg "${raindrop_criteria} mark \"${raindrop_mark}\", move scratchpad" >/dev/null
fi

i3-msg "[con_mark=\"${raindrop_mark}\"] scratchpad show, move position ${TARGET_X}px ${TARGET_Y}px, resize set ${TARGET_WIDTH}px ${TARGET_HEIGHT}px" >/dev/null
