set -euo pipefail

exec 9>"${XDG_RUNTIME_DIR:-/tmp}/gsimplecal-dropdown.lock"
flock 9

sel='.. | objects | select((.window_properties?.class? // "" | ascii_downcase) == "gsimplecal")'
conid() { i3-msg -t get_tree | jq -r "first($sel) | .id // empty"; }

# Close the calendar once the pointer has stayed off it (plus a small
# margin) for delay_ms. Runs detached so the click handler returns at
# once and a later toggle click is never blocked.
watch_calendar() {
  local con_id="$1" delay_ms="$2"
  local poll_ms=200 margin=8 out_ticks=0 ticks_needed
  local info cur_id wx wy ww wh loc mx my
  local re='x:([0-9]+) y:([0-9]+)'
  ticks_needed=$(( (delay_ms + poll_ms - 1) / poll_ms ))
  while :; do
    info="$(i3-msg -t get_tree | jq -r "first($sel) | [.id, .rect.x, .rect.y, .rect.width, .rect.height] | @tsv" || true)"
    [ -n "$info" ] || return 0
    read -r cur_id wx wy ww wh <<<"$info"
    [ "$cur_id" = "$con_id" ] || return 0

    loc="$(xdotool getmouselocation 2>/dev/null || true)"
    mx=""; my=""
    if [[ "$loc" =~ $re ]]; then
      mx="${BASH_REMATCH[1]}"
      my="${BASH_REMATCH[2]}"
    fi

    if [ -n "$mx" ] \
       && [ "$mx" -ge "$(( wx - margin ))" ] && [ "$mx" -lt "$(( wx + ww + margin ))" ] \
       && [ "$my" -ge "$(( wy - margin ))" ] && [ "$my" -lt "$(( wy + wh + margin ))" ]; then
      out_ticks=0
    else
      out_ticks=$(( out_ticks + 1 ))
      if [ "$out_ticks" -ge "$ticks_needed" ]; then
        i3-msg "[con_id=$con_id] kill" >/dev/null
        return 0
      fi
    fi
    sleep "$(( poll_ms / 1000 )).$(printf '%03d' "$(( poll_ms % 1000 ))")"
  done
}

# Single-instance toggle: a second click closes the calendar.
existing="$(conid)"
if [ -n "$existing" ]; then
  i3-msg "[con_id=$existing] kill" >/dev/null
  exit 0
fi

# gsimplecal self-positions from its config (flush under the clock)
# and self-floats via the i3 window rule.
gsimplecal 9>&- &

con_id=""
i=0
while [ "$i" -lt 150 ]; do
  con_id="$(conid)"
  [ -n "$con_id" ] && break
  sleep 0.02
  i=$((i + 1))
done
[ -n "$con_id" ] || exit 0

if [ "$delay_ms" -gt 0 ]; then
  watch_calendar "$con_id" "$delay_ms" 9>&- &
fi
exit 0
