#!/usr/bin/env bash
# gh-read - one GET request to GitHub's repository API, for the review agent
# that action.yml in this directory installs it for.
#
# Usage:
#   gh-read.sh <gh> <jq> repos/<owner>/<repo>/... [--raw] [--paginate] [--jq <filter>]
#
# The installed gh-read launcher fixes the two programs and the agent passes the
# rest. The agent reads text that anyone can post on GitHub, and its token can
# write to this repository, so `gh api` itself stays off its tool list: -X and
# -f turn a request into a write, a full URL sends it to another host, and gh's
# own --jq can print the environment. The filter runs in a jq that gets none of
# the job's tokens.

set -euo pipefail

usage() {
	echo "usage: gh-read repos/<owner>/<repo>/... [--raw] [--paginate] [--jq <filter>]" >&2
	exit 2
}

gh=$1
jq=$2
shift 2

path=
filter=
args=(api --method GET)
while [ "$#" -gt 0 ]; do
	case "$1" in
	--raw)
		args+=(--header "Accept: application/vnd.github.raw")
		;;
	--paginate)
		args+=(--paginate)
		;;
	--jq)
		if [ "$#" -lt 2 ] || [ -z "$2" ]; then usage; fi
		filter=$2
		shift
		;;
	repos/*)
		if [ -n "$path" ]; then usage; fi
		path=$1
		;;
	*)
		usage
		;;
	esac
	shift
done
if [[ ! "$path" =~ ^repos/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+([/?].*)?$ ]]; then
	usage
fi
# GitHub resolves dot segments, so repos/../user would leave repos/.
route=/${path%%[?#]*}/
route=${route//%2[eE]/.}
if [[ "$route" == */./* || "$route" == */../* ]]; then
	usage
fi

# Neither program inherits the job's environment, and gh gets its token without
# it showing in a command line. An absent configuration directory keeps gh from
# reading a file the agent or the pull request could have placed.
token=${GH_TOKEN:-${GITHUB_TOKEN:-}}
while IFS= read -r -d '' entry; do
	name=${entry%%=*}
	# An exported function has a name that unset rejects.
	if [[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then unset "$name"; fi
done </proc/self/environ
export HOME=/nonexistent

request() (
	export GH_CONFIG_DIR=/nonexistent GH_TOKEN=$token
	exec "$gh" "${args[@]}" "$path"
)

if [ -n "$filter" ]; then
	request | "$jq" -r -- "$filter"
else
	request
fi
