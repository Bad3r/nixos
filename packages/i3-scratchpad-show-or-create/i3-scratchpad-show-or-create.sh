set -euo pipefail

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
  echo "Usage: $0 <i3_mark> <launch_cmd> [window_class]" >&2
  echo "Example: $0 'scratch-emacs' 'emacsclient -c -a emacs'" >&2
  exit 1
fi

I3_MARK="$1"
LAUNCH_CMD="$2"
WINDOW_CLASS="${3:-}"

scratchpad_exists() {
  i3-msg -t get_marks \
    | jq -e --arg mark "${I3_MARK}" 'index($mark) != null' \
    >/dev/null
}

if scratchpad_exists; then
  i3-msg "[con_mark=\"${I3_MARK}\"] scratchpad show" >/dev/null
  exit 0
fi

# A second key press leaves the window to the first one, since showing it
# again would hide it and waiting could start the program once more.
exec 9>"${XDG_RUNTIME_DIR:-/tmp}/i3-scratchpad-${I3_MARK//\//_}.lock"
flock -n 9 || exit 0

if scratchpad_exists; then
  exit 0
fi

# X window ids, which survive an i3 restart, unlike container ids.
list_windows() {
  i3-msg -t get_tree \
    | jq -r --arg class "${WINDOW_CLASS}" '
        .. | objects
        | select(.window? and ($class == "" or .window_properties?.class? == $class))
        | .window
      ' \
    | sort
}

BEFORE="$(list_windows)"
eval "${LAUNCH_CMD}" 9>&- &
LAUNCH_PID=$!

WINDOW_ID=""
for ((i = 0; i < 300; i++)); do
  WINDOW_ID="$(comm -13 <(echo "${BEFORE}") <(list_windows) | head -n1)"
  [ -z "${WINDOW_ID}" ] || break
  # A launcher that hands over to another process exits with 0.
  kill -0 "${LAUNCH_PID}" 2>/dev/null || wait "${LAUNCH_PID}" || break
  sleep 0.1
done

if [ -z "${WINDOW_ID}" ]; then
  echo "Failed to detect new window for mark ${I3_MARK}" >&2
  exit 1
fi

# One message, so that a key press in between does not find the mark.
i3-msg "[id=${WINDOW_ID}] mark \"${I3_MARK}\", move scratchpad, scratchpad show" >/dev/null
