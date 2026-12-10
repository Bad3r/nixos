#!/usr/bin/env bash
# shellcheck shell=bash
# Covers scripts/lib/flake-ref.sh, the one predicate build.sh and
# scripts/cache-coverage.sh both read to decide whether a tree gets a path:
# reference. It is also the gate on the secrets guard: ensure_no_ignored_secrets
# returns 0 whenever PATH_REF_REASON is empty, and cache-coverage.sh runs the
# guard only when the reference it derived from that value starts with path:.
# The guard itself has a suite; the predicate deciding whether the guard applies
# had none, and hand-kept copies of this rule have already drifted once (before
# 65e8afbe the report hardcoded path: and copied unguarded on every run).
#
# The subject is sourced rather than executed. It has no shebang and defines one
# function for both callers to share. That function reads only its argument, so
# every case here is an argument and the reason it should print.
set -euo pipefail
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="${SCRIPT_DIR}/../../scripts/lib/flake-ref.sh"

if [[ ! -f ${SUT} ]]; then
	printf 'run.sh: SUT not found at %s\n' "${SUT}" >&2
	exit 2
fi
# shellcheck source-path=SCRIPTDIR source=../../scripts/lib/flake-ref.sh disable=SC1091
source "${SUT}"

tests_passed=0
tests_ran=()

pass() {
	tests_passed=$((tests_passed + 1))
	# The caller's name, so the tail of this file can assert that every case
	# defined here actually ran rather than trusting the invocation list.
	tests_ran+=("${FUNCNAME[1]}")
}

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}

# The reason string is the assertion, not a boolean: build.sh prints it in the
# notice that explains the missing system.configurationRevision, so the text is
# operator-visible and has to stay stable.
assert_reason() {
	local label="$1"
	local allow_dirty="$2"
	local want="$3"
	local got
	got="$(flake_path_ref_reason "${allow_dirty}")"
	[[ ${got} == "${want}" ]] || fail "${label}: expected [${want}], got [${got}]"
}

test_allow_dirty_takes_path() {
	assert_reason "allow-dirty as true" true "allow-dirty"
	assert_reason "allow-dirty as 1" 1 "allow-dirty"
	pass
}

# Exact match, not truthiness. Both callers take ALLOW_DIRTY from the
# environment, so an operator can spell it anything; build.sh's own message
# names --allow-dirty and ALLOW_DIRTY=1, and ensure_clean_git_tree gates on the
# same two literals, so a third spelling is refused consistently rather than
# half-honoured by whichever check is more generous. Every other value keeps
# the bare ref, linked worktrees included.
test_allow_dirty_accepts_only_the_two_documented_spellings() {
	local value
	for value in yes TRUE True on 0 false ""; do
		assert_reason "allow-dirty as ${value:-empty}" "${value}" ""
	done
	pass
}

test_allow_dirty_takes_path
test_allow_dirty_accepts_only_the_two_documented_spellings

# Asserted, not merely reported, for the reason tests/secrets-guard/run.sh
# states at the same place: the invocation list is hand-maintained, so a dropped
# line would cut coverage while the suite still exits 0 and prints a smaller
# number that nothing compares against.
missing=()
while IFS= read -r line; do
	fn="${line##* }"
	[[ ${fn} == test_* ]] || continue
	ran=0
	for name in "${tests_ran[@]}"; do
		if [[ ${name} == "${fn}" ]]; then
			ran=1
			break
		fi
	done
	[[ ${ran} -eq 1 ]] || missing+=("${fn}")
done < <(declare -F)

if [[ ${#missing[@]} -gt 0 ]]; then
	printf 'run.sh: defined but never reached pass: %s\n' "${missing[*]}" >&2
	printf 'run.sh: add it to the invocation list above, or delete it.\n' >&2
	exit 1
fi

printf '%d passed\n' "${tests_passed}"
