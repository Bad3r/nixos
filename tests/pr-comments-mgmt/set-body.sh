#!/usr/bin/env bash
set -euo pipefail

sut="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/scripts/gh-cli/pr-comments-mgmt.sh"
fixture="$(mktemp -d)"
trap 'rm -rf -- "${fixture}"' EXIT
export BODY_RECORD="${fixture}/body"
cat >"${fixture}/gh" <<'STUB'
#!/bin/sh
set -eu
[ "$#" -eq 7 ] && [ "$1 $2 $3 $4 $5 $6" = 'pr edit 1 --repo owner/repo --body' ] || exit 97
printf '%s' "$7" >"${BODY_RECORD}"
STUB
chmod +x "${fixture}/gh"
export PATH="${fixture}:${PATH}"
printf '%s' 'previous body' >"${BODY_RECORD}"
rc=0
"${sut}" --pr owner/repo#1 set-body release notes 2>"${fixture}/stderr" || rc=$?
if [[ ${rc} -ne 1 || $(<"${BODY_RECORD}") != 'previous body' ]]; then
	printf 'set-body release notes: rc=%d, fixture body=%s\n' "${rc}" "$(<"${BODY_RECORD}")" >&2
	exit 1
fi
grep -q 'exactly one' "${fixture}/stderr"
"${sut}" --pr owner/repo#1 set-body 'release notes'
[[ $(<"${BODY_RECORD}") == 'release notes' ]]
