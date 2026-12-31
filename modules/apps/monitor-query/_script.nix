# Shell library for X11 primary monitor detection (RUNTIME)
# This is meant to be SOURCED by bash scripts, not executed directly
#
# Provides: query_primary_monitor function
# Exports: SCRATCHPAD_MONITOR_WIDTH, SCRATCHPAD_MONITOR_HEIGHT,
#          SCRATCHPAD_MONITOR_X, SCRATCHPAD_MONITOR_Y
#
# Usage:
#   . "${monitor-query}"
#   query_primary_monitor
#   echo "Monitor: ${SCRATCHPAD_MONITOR_WIDTH}x${SCRATCHPAD_MONITOR_HEIGHT}"
{ writeText }:

writeText "monitor-query" (builtins.readFile ./_monitor-query.sh)
