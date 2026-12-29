#!/usr/bin/env bash
# Covers .github/actions/gh-read: gh-read sends only GET requests under repos/
# and hides the job's environment, and gh-guard refuses gh's own --jq. A stub
# stands in for gh and records what it was given.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
gh_read=$root/.github/actions/gh-read/gh-read.sh
gh_guard=$root/.github/actions/gh-read/gh-guard.sh
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
jq=$(command -v jq)
bash=$(command -v bash)

cat >"$work/gh" <<STUB
#!$bash
printf '%s\n' "\$@" >"$work/args"
export -p >"$work/env"
[ "\${GH_TOKEN:-}" = secret-token ] || echo "no token" >>"$work/args"
[ ! -e "$work/fail" ] || exit 1
echo '{"name":"value"}'
STUB
chmod +x "$work/gh"

fail() {
	echo "FAIL: $1" >&2
	exit 1
}

run() {
	: >"$work/args"
	GH_TOKEN=secret-token OTHER_SECRET=x GH_HOST=example.org \
		bash "$gh_read" "$work/gh" "$jq" "$@"
}

sent() {
	local expected
	expected=$(printf '%s\n' "$@")
	[ "$(<"$work/args")" = "$expected" ] ||
		fail "sent $(tr '\n' ' ' <"$work/args"), expected $*"
}

refused() {
	if run "$@" >/dev/null 2>&1; then fail "accepted: $*"; fi
	[ ! -s "$work/args" ] || fail "gh ran for: $*"
}

run 'repos/o/r/contents/a.nix?ref=v1' --raw >/dev/null
sent api --method GET --header 'Accept: application/vnd.github.raw' 'repos/o/r/contents/a.nix?ref=v1'
run repos/o/r/pulls/1/comments --paginate >/dev/null
sent api --method GET --paginate repos/o/r/pulls/1/comments
run repos/o/r/compare/v1...v2 >/dev/null
sent api --method GET repos/o/r/compare/v1...v2
run repos/o/.github >/dev/null
sent api --method GET repos/o/.github

if grep -qE '^declare -x (OTHER_SECRET|GH_HOST)=' "$work/env"; then
	fail "gh inherited the job's environment"
fi
[ "$(run repos/o/r --jq .name)" = value ] || fail "the filter did not run"
[ "$(run repos/o/r --jq '[env | has("GH_TOKEN", "OTHER_SECRET")] | any')" = false ] ||
	fail "the filter can read the job's environment"

refused
refused user
refused graphql
refused repos/o
refused https://example.org/repos/o/r
refused repos/o/r -X DELETE
refused repos/o/r -f a=b
refused repos/o/r repos/o/s
refused repos/o/r --jq
refused repos/../user
refused repos/o/..
refused repos/o/r/../../../user
refused repos/o/r/%2e%2E/x
refused 'repos/o/..?a=b'
refused 'repos/o/r/..#a'

touch "$work/fail"
if run repos/o/r --jq . >/dev/null 2>&1; then
	fail "a failed request passed through the filter"
fi
rm "$work/fail"

guard() {
	: >"$work/args"
	GH_TOKEN=secret-token bash "$gh_guard" "$work/gh" "$@"
}

guard pr view 1 --json title >/dev/null
sent pr view 1 --json title
guard pr view 1 -Ro/query >/dev/null
sent pr view 1 -Ro/query
for flag in --jq --jq=env -q -qenv -cq; do
	if guard pr view 1 --json title "$flag" env >/dev/null 2>&1; then
		fail "gh-guard accepted $flag"
	fi
	[ ! -s "$work/args" ] || fail "gh ran for $flag"
done

echo "ci-gh-read: all cases passed"
