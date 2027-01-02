#!/usr/bin/env bash
# Add one commit's package list to the package-versions branch of a remote.
#
# The branch is always one commit without a parent and holds the lists of recent
# commits on main. The credential scan of check.yml reads every version of every
# branch, so a growing history would slow each pull request down.
set -euo pipefail

if [ "$#" -ne 2 ]; then
	echo "usage: publish-package-versions.sh <list.json> <remote-url>" >&2
	exit 2
fi
list=$(realpath "$1")
remote=$2
branch=package-versions
# Depth of main whose lists stay, about ten days at 540 commits a month.
kept_depth=200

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

blob=$(git hash-object -w "$list")
# Runs for other commits push to the same branch, so a rejected push starts
# again from the new tip.
for attempt in 1 2 3 4 5; do
	if ! tip=$(git ls-remote "$remote" "refs/heads/$branch" | cut -f1); then
		echo "::error::not published: cannot read $branch; $summary"
		exit 1
	fi
	git read-tree --empty
	if [ -n "$tip" ]; then
		git fetch --quiet --depth=1 "$remote" "$tip"
		git read-tree "$tip"
		if [ "$(git rev-parse --quiet --verify ":$commit.json")" = "$blob" ]; then
			echo "already published: $summary"
			exit 0
		fi
	fi

	# After the branch, so that main holds every commit that has a list.
	git fetch --quiet --depth="$kept_depth" "$remote" refs/heads/main
	# A variable, because a failure inside <(...) would go unseen and remove every list.
	recent=$(git rev-list FETCH_HEAD | sed 's/$/.json/' | sort)
	comm -23 <(git ls-files | sort) <(printf '%s\n' "$recent") |
		git update-index --force-remove --stdin
	git update-index --add --cacheinfo "100644,$blob,$commit.json"
	new=$(git commit-tree -m "Package versions up to $commit" "$(git write-tree)")
	# An empty tip only creates the branch.
	if git push --quiet --force-with-lease="refs/heads/$branch:$tip" \
		"$remote" "$new:refs/heads/$branch"; then
		echo "published: $summary, $(git ls-files | wc -l) lists on the branch"
		exit 0
	fi
	echo "push $attempt was rejected"
	sleep "$((attempt * 2))"
done
echo "::error::not published: every push was rejected; $summary"
exit 1
