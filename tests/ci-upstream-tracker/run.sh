#!/usr/bin/env bash
# shellcheck shell=bash
# Fixture-driven tests for upstream-tracker.sh.
# Uses UPSTREAM_TRACKER_OFFLINE_MOCKS so no live API calls fire.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/../../.github/scripts/upstream-tracker.sh"
FAKE_NOW="2026-04-20T18:17Z"

if [[ ! -x $SUT ]]; then
	printf 'run.sh: SUT not executable at %s\n' "$SUT" >&2
	exit 2
fi

pass=0
fail=0
failures=()

shopt -s nullglob
for fixture in "$SCRIPT_DIR/fixtures"/*.md; do
	name="$(basename "$fixture" .md)"
	expected="$SCRIPT_DIR/golden/$name.json"
	mocks_dir="$SCRIPT_DIR/api-mocks/$name"
	[[ -d $mocks_dir ]] || mocks_dir="$SCRIPT_DIR/api-mocks/_empty"

	if [[ ! -f $expected ]]; then
		printf 'FAIL: %s — missing golden %s\n' "$name" "$expected" >&2
		failures+=("$name")
		fail=$((fail + 1))
		continue
	fi

	stderr_file="$(mktemp)"
	actual_raw="$(UPSTREAM_TRACKER_FAKE_NOW="$FAKE_NOW" \
		UPSTREAM_TRACKER_OFFLINE_MOCKS="$mocks_dir" \
		UPSTREAM_TRACKER_PARSE_ONLY=1 \
		"$SUT" <"$fixture" 2>"$stderr_file")"

	diff_out="$(diff -u \
		<(printf '%s' "$actual_raw" | jq -S .) \
		<(jq -S . "$expected") || true)"

	if [[ -n $diff_out ]]; then
		printf 'FAIL: %s\n' "$name" >&2
		printf '%s\n' "$diff_out" >&2
		if [[ -s $stderr_file ]]; then
			printf '  script stderr:\n' >&2
			sed 's/^/    /' "$stderr_file" >&2
		fi
		failures+=("$name")
		fail=$((fail + 1))
	else
		pass=$((pass + 1))
	fi
	rm -f "$stderr_file"
done

# Dynamic parse-only checks keep CRLF, tab, and trailing-space inputs intact
# (mdformat normalizes .md fixture files to LF and strips trailing spaces).
check_parse_only() {
	local name="$1" mocks_dir="$2" expected_file="$3" jq_check="$4"
	local input_file="$5" actual_raw stderr_file diff_out
	stderr_file="$(mktemp)"
	actual_raw="$(UPSTREAM_TRACKER_FAKE_NOW="$FAKE_NOW" \
		UPSTREAM_TRACKER_OFFLINE_MOCKS="$mocks_dir" \
		UPSTREAM_TRACKER_PARSE_ONLY=1 \
		"$SUT" <"$input_file" 2>"$stderr_file")"
	if [[ -n $expected_file ]]; then
		diff_out="$(diff -u \
			<(printf '%s' "$actual_raw" | jq -S .) \
			<(jq -S . "$expected_file") || true)"
		if [[ -n $diff_out ]]; then
			printf 'FAIL: %s\n%s\n' "$name" "$diff_out" >&2
			if [[ -s $stderr_file ]]; then
				printf '  script stderr:\n' >&2
				sed 's/^/    /' "$stderr_file" >&2
			fi
			failures+=("$name")
			fail=$((fail + 1))
		else
			pass=$((pass + 1))
		fi
	elif printf '%s' "$actual_raw" | jq -e "$jq_check" >/dev/null; then
		pass=$((pass + 1))
	else
		printf 'FAIL: %s — jq check failed: %s\n' "$name" "$jq_check" >&2
		printf '  actual: %s\n' "$actual_raw" >&2
		if [[ -s $stderr_file ]]; then
			printf '  script stderr:\n' >&2
			sed 's/^/    /' "$stderr_file" >&2
		fi
		failures+=("$name")
		fail=$((fail + 1))
	fi
	rm -f "$stderr_file"
}

ws_dir="$(mktemp -d)"
ws_mocks="$SCRIPT_DIR/api-mocks/02-blocker-pr-merged"
ws_fixture="$SCRIPT_DIR/fixtures/02-blocker-pr-merged.md"
ws_golden="$SCRIPT_DIR/golden/02-blocker-pr-merged.json"
sed 's/$/\r/' "$ws_fixture" >"$ws_dir/crlf.md"
check_parse_only "dynamic-crlf" "$ws_mocks" "$ws_golden" "" "$ws_dir/crlf.md"
sed 's/blocker https:/blocker\thttps:/; s/ - /\t- /' "$ws_fixture" >"$ws_dir/tabs.md"
check_parse_only "dynamic-tabs" "$ws_mocks" "" \
	'(.refs | length == 1) and .refs[0].state == "merged" and .refs[0].note == "r-ryantm envfs bump" and .warnings == [] and .would_transition_label == true' \
	"$ws_dir/tabs.md"
sed '/^blocker /s/^/  /; /^  blocker /s/ - .*$/  /' "$ws_fixture" >"$ws_dir/spaces.md"
check_parse_only "dynamic-spaces" "$ws_mocks" "" \
	'(.refs | length == 1) and .refs[0].state == "merged" and .warnings == [] and .would_transition_label == true' \
	"$ws_dir/spaces.md"
# A hyphen in build metadata must not opt into prerelease releases.
mkdir "$ws_dir/build-meta-target"
cat >"$ws_dir/build-meta-target/repos__example__proj__releases__Q__per_page__E__30.json" <<'JSON'
{"status": 200, "body": [{"tag_name": "v1.5.0", "draft": false, "prerelease": true}]}
JSON
sed 's/target >= 1.2.3/target >= 1.2.3+build-1/' \
	"$SCRIPT_DIR/fixtures/39-release-stream-build-metadata.md" >"$ws_dir/build-meta-target.md"
check_parse_only "dynamic-build-meta-target" "$ws_dir/build-meta-target" "" \
	'(.refs | length == 1) and .refs[0].state == "pending" and .warnings == []' \
	"$ws_dir/build-meta-target.md"
rm -r "$ws_dir"

# Live mode against a stub gh: issues 7 and 8 with the same merged blocker and
# related issue.
live_dir="$(mktemp -d)"
mkdir "$live_dir/bin"
printf '#!%s\n' "$(command -v bash)" >"$live_dir/bin/gh"
cat >>"$live_dir/bin/gh" <<'GH'
call="$1 $2"
case "$call" in
"issue list") call=list ;;
"issue view") [[ $* == *comments* ]] && call=comments || call=body ;;
"issue edit") call="${4#--}" ;;
"issue comment") call=comment ;;
api*/pulls/*) call=blocker ;;
api*/issues/*) call=related ;;
esac
case "$call" in
add-label | remove-label) printf '%s %s %s\n' "$call" "$3" "$5" >>"$GH_CALLS" ;;
comment) printf '%s %s\n' "$call" "$3" >>"$GH_CALLS" ;;
esac
# "<call> <HTTP status>": that call fails. A call about issue 7 or 8 itself fails
# for 7 only; one about their references fails for both.
if [[ $GH_FAIL == "$call "* && ( $1 == api || $3 == 7 ) ]]; then
	echo "gh: stub (HTTP ${GH_FAIL#* })" >&2
	exit 1
fi
case "$call" in
list) printf '7\n8\n' ;;
body)
	labels='status(blocked-upstream)'
	[[ $GH_FAIL == reopened && $3 == 7 ]] && labels+=' status(ready-to-unblock)'
	jq -n --rawfile body "$GH_BODY" --arg labels "$labels" \
		'{body: $body, labels: ($labels | split(" ") | map({name: .}))}'
	;;
blocker)
	if [[ $GH_FAIL == reopened ]]; then echo '{"state":"open","merged":false}'; else echo '{"state":"closed","merged":true}'; fi
	;;
related) echo '{"state":"open"}' ;;
esac
GH
chmod +x "$live_dir/bin/gh"
sed '/^### Upstream issues/,/^### Upstream rel/s|^none$|related https://github.com/owner/repo/issues/9 - note|' \
	"$SCRIPT_DIR/fixtures/02-blocker-pr-merged.md" >"$live_dir/body.md"

# live <failing call, "none" or "reopened"> <expected status> <expected changes>
live() {
	local status=0 calls
	: >"$live_dir/calls"
	env PATH="$live_dir/bin:$PATH" GH_FAIL="$1" GH_CALLS="$live_dir/calls" \
		GH_BODY="$live_dir/body.md" "$SUT" >"$live_dir/output" 2>&1 || status=$?
	calls="$(paste -sd, "$live_dir/calls")"
	if [[ $status == "$2" && $calls == "$3" ]]; then
		pass=$((pass + 1))
	else
		printf 'FAIL: live %s: status %s, calls %s\n' "$1" "$status" "$calls" >&2
		sed 's/^/    /' "$live_dir/output" >&2
		failures+=("live-$1")
		fail=$((fail + 1))
	fi
}
ready='status(ready-to-unblock)' blocked='status(blocked-upstream)'
swap7="add-label 7 $ready,comment 7,remove-label 7 $blocked"
swap8="add-label 8 $ready,comment 8,remove-label 8 $blocked"
live none 0 "$swap7,$swap8"
live 'blocker 404' 0 ''
live 'blocker 401' 1 ''
live 'blocker 451' 0 ''
live reopened 0 "remove-label 7 $ready"
live 'related 410' 0 "$swap7,$swap8"
live 'related 451' 0 "$swap7,$swap8"
live 'related 502' 1 ''
live 'body 502' 1 "$swap8"
live 'comments 502' 1 "$swap8"
live 'add-label 502' 1 "add-label 7 $ready,$swap8"
live 'comment 502' 1 "add-label 7 $ready,comment 7,$swap8"
live 'remove-label 502' 1 "$swap7,$swap8"
rm -r "$live_dir"

printf '%d passed, %d failed\n' "$pass" "$fail"
if ((fail > 0)); then
	printf 'failed fixtures: %s\n' "${failures[*]}"
	exit 1
fi
