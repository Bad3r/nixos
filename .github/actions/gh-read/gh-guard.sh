#!/usr/bin/env bash
# gh-guard - gh without --jq, for the agent that action.yml in this directory
# installs it for.
#
# Usage: gh-guard.sh <gh> [<gh-argument>...]
#
# gh's own jq filters can read the environment, so `gh pr view --json number
# --jq env` prints the job's tokens. A permission rule matches the command's
# text, so the refusal is here, after the shell has parsed it.

set -euo pipefail

gh=$1
shift

for arg in "$@"; do
	case "$arg" in
	# -R takes the rest of the argument as the repository.
	-R*) ;;
	# The second pattern is -q, alone or in a group such as -cq.
	--jq | --jq=* | -[!-]*q* | -q*)
		echo "gh-guard: $arg is not available to the agent; pipe --json output into jq" >&2
		exit 2
		;;
	esac
done

exec "$gh" "$@"
