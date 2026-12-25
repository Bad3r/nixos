#!/usr/bin/env bash
# Put git-guard first on PATH as git: /usr/local/bin comes before git's own
# directory.

set -euo pipefail

git=$(command -v git)
if [ "$git" = /usr/local/bin/git ]; then
	echo "::error::git is already in /usr/local/bin"
	exit 1
fi

sudo install -D -m 0755 "$(dirname "$0")/git-guard.sh" \
	/usr/local/libexec/git-guard
printf '#!/bin/bash\nexec /usr/local/libexec/git-guard %q "$@"\n' "$git" |
	sudo tee /usr/local/bin/git >/dev/null
sudo chmod 0755 /usr/local/bin/git

hash -r
refusal=$(git version --output 2>&1 || true)
if [[ "$refusal" != git-guard:* ]]; then
	echo "::error::git-guard is not the first git on PATH"
	exit 1
fi
git version
