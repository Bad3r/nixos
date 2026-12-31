# shellcheck shell=bash
# The Nix module sets the values.
# shellcheck disable=SC2154
set -euo pipefail

# Source monitor detection library (from overlay: pkgs.monitor-query)
# shellcheck source=/dev/null
. "$monitor_query"

# Query primary monitor (sets SCRATCHPAD_MONITOR_* variables)
query_primary_monitor

# Calculate dimensions using pure bash arithmetic
screen_width="$SCRATCHPAD_MONITOR_WIDTH"
screen_height="$SCRATCHPAD_MONITOR_HEIGHT"
screen_x="$SCRATCHPAD_MONITOR_X"
screen_y="$SCRATCHPAD_MONITOR_Y"

# Calculate dimensions with scale applied to content area, not offsets
# Scale is applied to the window size, offsets remain screen-relative
scaled_content_width=$((screen_width * WIDTH_PERCENT * SCALE_PERCENT / 100 / 100))
scaled_content_height=$(((screen_height - TOP_OFFSET - BOTTOM_OFFSET) * SCALE_PERCENT / 100))

# A scale above 100 must not push the window past the edges
scaled_content_width=$((scaled_content_width < screen_width ? scaled_content_width : screen_width))
max_height=$((screen_height - TOP_OFFSET - BOTTOM_OFFSET))
scaled_content_height=$((scaled_content_height < max_height ? scaled_content_height : max_height))

# Subtract offsets AFTER scaling (offsets are screen-relative, not scaled)
target_width=$((scaled_content_width - SIDE_OFFSET))
target_height=$scaled_content_height

# Calculate X position based on configured position
case "$POSITION" in
left)
	target_x=$((screen_x + SIDE_OFFSET))
	;;
center)
	target_x=$((screen_x + (screen_width - target_width) / 2))
	;;
right | *)
	target_x=$((screen_x + screen_width - target_width - SIDE_OFFSET))
	;;
esac

target_y=$((screen_y + TOP_OFFSET))

# Output in eval-able format
echo "TARGET_WIDTH=$target_width"
echo "TARGET_HEIGHT=$target_height"
echo "TARGET_X=$target_x"
echo "TARGET_Y=$target_y"
