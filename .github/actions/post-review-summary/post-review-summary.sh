#!/usr/bin/env bash
# post-review-summary - post the final message of a Claude Code run on a pull
# request. action.yml in this directory sets the environment.

set -euo pipefail

jq -r '[.[] | select(.type == "result")] | last
	| .permission_denials // [] | .[]
	| "denied: \(.tool_name) \(.tool_input | tostring | .[0:300])"' \
	"$EXECUTION_FILE"

# modelUsage counts what ran, so an alias or a fallback shows as the model that
# answered. The most expensive one did the review; small helper calls can use
# another.
model=$(jq -r '[.[] | select(.type == "result")] | last
	| .modelUsage // {} | to_entries | max_by(.value.costUSD // 0)
	| .key // "unknown"' "$EXECUTION_FILE")
echo "model: $model"

summary=$(jq -r '[.[] | select(.type == "result")] | last
	| select(.subtype == "success" and (.is_error | not))
	| .result // empty' "$EXECUTION_FILE")
if [ -z "$summary" ]; then
	jq -r '[.[] | select(.type == "result")] | last
		| "::error::Claude Code returned no summary"
			+ " (subtype=\(.subtype // "none"),"
			+ " is_error=\(.is_error | tostring))"' \
		"$EXECUTION_FILE"
	exit 1
fi

body="$RUNNER_TEMP/review-summary.md"
{
	echo "### $TITLE"
	echo
	echo "Head commit: $HEAD_SHA"
	echo "Model: $model"
	echo
	printf '%s\n' "$summary"
} >"$body"

comment=
if [ "$STICKY" = true ]; then
	comment=$(gh api --paginate \
		"repos/$GITHUB_REPOSITORY/issues/$PR_NUMBER/comments?per_page=100" |
		jq -rs --arg heading "### $TITLE" '[.[][]
			| select(.user.login == "github-actions[bot]")
			| select(.body | split("\n")[0] | rtrimstr("\r") == $heading)]
			| last | .id // empty')
fi
if [ -n "$comment" ]; then
	gh api --method PATCH --silent \
		"repos/$GITHUB_REPOSITORY/issues/comments/$comment" -F "body=@$body"
else
	gh pr comment "$PR_NUMBER" --repo "$GITHUB_REPOSITORY" --body-file "$body"
fi
