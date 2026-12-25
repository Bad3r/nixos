#!/usr/bin/env bash
# git-guard - git without --output, for the review agents.
#
# Usage: git-guard.sh <git> [<git-argument>...]
#
# `git diff`, `git log` and `git show` write any file the runner user can
# through --output, which includes the files that set the environment of the
# job's later steps. A permission rule matches the command's text, so the
# refusal is here, after the shell has parsed it. Git also takes a shortened
# option, and no other option these commands need starts with --ou.

set -euo pipefail

git=$1
shift

for arg in "$@"; do
	case "$arg" in
	--ou*)
		echo "git: $arg is not available to the review agent" >&2
		exit 2
		;;
	esac
done

exec "$git" "$@"
