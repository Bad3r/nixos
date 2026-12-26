#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

sut="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/scripts/hooks/sync-pre-commit-hooks.sh"
repo="$(mktemp -d)"
trap 'cd / && rm -rf -- "${repo}"' EXIT
cd "${repo}"
git init -q
mkdir -p scripts/hooks
printf 'repos: []\n' >expected
cp expected .git/hooks/pre-commit-config.yaml
printf '#%8192s\nrepos: []\n' '' >scripts/hooks/pre-commit-config.yaml
if (
	trap '' XFSZ
	ulimit -f 1
	"${sut}"
) 2>error; then
	echo 'sync accepted an incomplete copy' >&2
	exit 1
fi
grep -qi 'file too large' error
cmp expected .git/hooks/pre-commit-config.yaml
shopt -s nullglob
leftovers=(.git/hooks/pre-commit-config.yaml.*)
[[ ${#leftovers[@]} -eq 0 ]]

for hook in pre-commit pre-push; do
	git config "hook.prek-managed-${hook}.event" "${hook}"
	git config "hook.prek-managed-${hook}.command" "PREK=prek; exec prek hook-impl --hook-type=${hook}"
done
"${sut}"
cmp scripts/hooks/pre-commit-config.yaml .git/hooks/pre-commit-config.yaml
