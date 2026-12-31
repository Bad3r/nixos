# shellcheck shell=bash
# antigravity-notify.nix sets filter, the jq program that writes summary and body.
# shellcheck disable=SC2154
tailBytes=$((4 << 20))
payload=$(cat)
transcript=$(jq -er 'objects | .transcriptPath // ""' <<<"$payload")
steps='[]'
# Without its transcript the toast still shows, with a generic body.
# The read is bounded by bytes, since one tool result can be huge; a
# cut first record is dropped.
if [ -n "$transcript" ]; then
	if ! size=$(stat -L -c %s -- "$transcript") || ! steps=$(
		tail -c "$tailBytes" -- "$transcript" |
			if [ "$size" -gt "$tailBytes" ]; then tail -n +2; else cat; fi |
			jq -cs '[.[] | objects | select(.type == "USER_INPUT" or .type == "PLANNER_RESPONSE") | {type, content}]'
	); then
		echo "antigravity-notify: unreadable transcript $transcript" >&2
		steps='[]'
	elif [ "$steps" = '[]' ] && [ "$size" -gt "$tailBytes" ]; then
		echo "antigravity-notify: no complete turn step in the last $tailBytes bytes of $transcript" >&2
	fi
fi
fields=$(jq -r -f "$filter" <(printf '%s\n' "$payload") <(printf '%s\n' "$steps"))
if [ -z "$fields" ]; then
	exit 0
fi
summary=Antigravity
body=
eval "$fields"
exec notify-send --app-name=Antigravity --icon=antigravity -- "$summary" "$body"
