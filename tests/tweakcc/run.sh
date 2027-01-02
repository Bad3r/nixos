#!/usr/bin/env bash
# shellcheck shell=bash
# Verifies that the tweakcc wrapper keeps the caller's working directory.
set -euo pipefail
export LC_ALL=C

if ! SUT="${TWEAKCC:-$(command -v tweakcc)}"; then
	printf 'run.sh: tweakcc is not on PATH; build the script-tests check or set TWEAKCC\n' >&2
	exit 2
fi

tmpdir="$(mktemp -d)"
trap 'rm -r "${tmpdir}"' EXIT

tests_passed=0

pass() {
	tests_passed=$((tests_passed + 1))
}

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}

# 1. --list-patches works from an arbitrary working directory.
mkdir -p "${tmpdir}/work"
output="$(cd "${tmpdir}/work" && "${SUT}" --list-patches)"
grep -qF 'themes' <<<"${output}" || fail "--list-patches failed from temp cwd"
pass

# 2. Relative input path resolves against the caller's cwd, not the store dir.
printf '#!/usr/bin/env node\nconsole.log("hi");\n' >"${tmpdir}/work/cli.js"
rc=0
err="$(cd "${tmpdir}/work" && "${SUT}" unpack ./out.js ./cli.js 2>&1)" || rc=$?
[[ ${rc} -ne 0 ]] || fail "unpack unexpectedly succeeded on dummy cli.js"
grep -qF "${tmpdir}/work/cli.js" <<<"${err}" ||
	fail "relative path did not resolve against caller cwd: ${err}"
! grep -qF "Unable to detect installation type from path './cli.js'" <<<"${err}" ||
	fail "wrapper still changed cwd before invoking tweakcc: ${err}"
pass

printf 'tweakcc: %d tests passed\n' "${tests_passed}"
