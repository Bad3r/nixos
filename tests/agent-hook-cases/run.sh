# shellcheck shell=bash
# modules/agents/hooks.nix sets hook, the hook under test, and cases, a JSON file with
# its test cases by expected answer.
# shellcheck disable=SC2154
set -euo pipefail
fail=0
for expect in deny ask allow abstain; do
	while IFS= read -r case; do
		"$hook" <<<"$case" >hook-out
		if jq -e 'type == "object" and has("toolCall")' <<<"$case" >/dev/null 2>&1; then
			# Only zero-byte stdout is known to defer to agy's own permissions.
			if [ ! -s hook-out ]; then
				got=abstain
			else
				got="$(jq -rs '
          if length == 1 and (.[0] | type == "object") and ((.[0].decision // "") | type == "string" and length > 0)
          then .[0].decision | if . == "abstain" then "invalid-decision" else . end
          else "missing-decision"
          end
        ' hook-out)"
			fi
		else
			got="$(jq -rs '.[0].hookSpecificOutput.permissionDecision // "allow"' hook-out)"
		fi
		if [ "$got" != "$expect" ]; then
			echo "expected $expect, got $got: $case" >&2
			fail=1
		fi
	done < <(jq -r ".$expect // [] | .[] | if type == \"string\" then . else tojson end" "$cases")
done
[ "$fail" -eq 0 ]
touch "$out"
