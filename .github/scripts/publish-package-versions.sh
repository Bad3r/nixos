#!/usr/bin/env bash
# Add one commit's package list to the package-versions branch of a remote.
set -euo pipefail

if [ "$#" -ne 2 ]; then
	echo "usage: publish-package-versions.sh <list.json> <remote-url>" >&2
	exit 2
fi
list=$(realpath "$1")
remote=$2
branch=package-versions

commit=$(jq -er 'select(.schema_version == 1 and (.packages | length) > 0) | .commit' "$list")
if ! [[ "$commit" =~ ^[0-9a-f]{40}$ ]]; then
	echo "::error::the list names no full commit hash: $commit"
	exit 1
fi
summary="commit $commit, $(jq '.packages | length' "$list") packages"

cd "$(mktemp -d)"
git init --quiet
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

# Runs for other commits push to the same branch, so a rejected push starts
# again from the new tip.
for attempt in 1 2 3 4 5; do
	# 2 is "no such branch"; anything else is a failed read.
	status=0
	git ls-remote --exit-code --heads "$remote" "refs/heads/$branch" >/dev/null || status=$?
	case "$status" in
	0)
		git fetch --quiet --depth=1 "$remote" "refs/heads/$branch"
		git checkout --quiet --force --detach FETCH_HEAD
		;;
	2) git checkout --quiet --orphan "new-$attempt" ;;
	*)
		echo "::error::not published: cannot read $branch; $summary"
		exit 1
		;;
	esac

	cp "$list" "$commit.json"
	git add "$commit.json"
	if [ "$status" -eq 0 ] && git diff --cached --quiet; then
		echo "already published: $summary"
		exit 0
	fi
	git commit --quiet --message "$commit"
	if git push --quiet "$remote" "HEAD:refs/heads/$branch"; then
		echo "published: $summary"
		exit 0
	fi
	echo "push $attempt was rejected"
	sleep "$((attempt * 2))"
done
echo "::error::not published: every push was rejected; $summary"
exit 1
