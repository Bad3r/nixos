#!/usr/bin/env bash
# shellcheck shell=bash
# Covers scripts/lib/heavy-builds.sh. nix and nix-store are stand-ins that serve
# a fixed plan and record every build they are asked for.
set -euo pipefail
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${SCRIPT_DIR}/../.."
SUT="${ROOT}/scripts/lib/heavy-builds.sh"
# shellcheck source-path=SCRIPTDIR source=../../scripts/lib/heavy-builds.sh disable=SC1091
source "${SUT}"

tmpdir="$(mktemp -d)"
trap 'rm -rf -- "${tmpdir}"' EXIT
export STUB_DIR="${tmpdir}"
mkdir "${tmpdir}/bin"

# The build sandbox has no /usr/bin/env.
printf '#!%s\n' "${BASH}" | tee "${tmpdir}/bin/nix" >"${tmpdir}/bin/nix-store"
cat >>"${tmpdir}/bin/nix" <<'STUB'
case "$1 $2" in
"build --dry-run")
	cat "${STUB_DIR}/dry-run" >&2
	exit "${STUB_DRY_RUN_STATUS:-0}"
	;;
"derivation show")
	cat >"${STUB_DIR}/shown"
	[[ -z ${STUB_SHOW_FAILS:-} ]] || exit 1
	cat "${STUB_DIR}/derivations.json"
	;;
"build --out-link")
	if [[ $3 == */plan ]]; then
		printf '%s\n' "$4" >"${STUB_DIR}/plan"
		exit
	fi
	;;&
"build "*)
	[[ -e ${STUB_DIR}/plan ]] || exit 1
	printf '%s\n' "$*" >>"${STUB_DIR}/builds"
	[[ $* != *" --stdin "* ]] || cat >>"${STUB_DIR}/builds"
	[[ -z ${STUB_FAIL:-} || $* != *"${STUB_FAIL}"* ]]
	;;
esac
STUB
# The closure size of each derivation is the number in front of its name. The
# referrers file names what depends on a failed derivation.
cat >>"${tmpdir}/bin/nix-store" <<'STUB'
if [[ $2 == "--referrers-closure" ]]; then
	printf '%s\n' "${@:3}"
	cat "${STUB_DIR}/referrers"
	exit
fi
name="${3##*/}"
seq "${name%%-*}"
STUB
chmod +x "${tmpdir}/bin/nix" "${tmpdir}/bin/nix-store"
PATH="${tmpdir}/bin:${PATH}"

tests_passed=0
pass() { tests_passed=$((tests_passed + 1)); }
fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}

# torch (big-parallel) needs glue, and glue needs duckdb (listed by name).
write_plan() {
	cat >"${tmpdir}/dry-run" <<'PLAN'
warning: unrelated /nix/store/1-noise.drv
these 5 derivations will be built:
  /nix/store/30-torch.drv
  /nix/store/20-glue.drv
  /nix/store/10-duckdb.drv
  /nix/store/5-duckdb-src.drv
  /nix/store/40-system.drv
these 2 paths will be fetched (1.0 MiB download, 2.0 MiB unpacked):
  /nix/store/9-fetched
PLAN
	cat >"${tmpdir}/derivations.json" <<'JSON'
{"version": 4, "derivations": {
  "30-torch.drv": {"name": "torch-2.15.0", "outputs": {"out": {"path": "x"}}, "env": {},
    "structuredAttrs": {"requiredSystemFeatures": ["big-parallel"]},
    "inputs": {"drvs": {"20-glue.drv": {"outputs": ["dev", "out"]}, "8-cached.drv": {"outputs": ["out"]}}}},
  "20-glue.drv": {"name": "glue-1.0", "outputs": {"out": {"path": "x"}}, "env": {},
    "inputs": {"drvs": {"10-duckdb.drv": {"outputs": ["out"]}}}},
  "10-duckdb.drv": {"name": "python3.13-duckdb-1.5.5", "outputs": {"out": {"path": "x"}}, "env": {},
    "inputs": {"drvs": {"5-duckdb-src.drv": {"outputs": ["out"]}}}},
  "5-duckdb-src.drv": {"name": "duckdb-1.5.5-source", "outputs": {"out": {"hash": "sha256-x"}}, "env": {},
    "inputs": {"drvs": {}}},
  "40-system.drv": {"name": "nixos-system", "outputs": {"out": {"path": "x"}},
    "env": {"requiredSystemFeatures": "kvm"},
    "inputs": {"drvs": {"30-torch.drv": {"outputs": ["out"]}}}}
}}
JSON
	rm -f "${tmpdir}/builds" "${tmpdir}/shown" "${tmpdir}/plan"
	: >"${tmpdir}/referrers"
}

run() { heavy_builds_first .#sys "${ROOT}/scripts/heavy-builds.txt" "${tmpdir}/roots" "$@"; }

DUCKDB_BUILDS="build --no-link /nix/store/5-duckdb-src.drv^out --max-jobs 12
build --out-link ${tmpdir}/roots/10-duckdb /nix/store/10-duckdb.drv^* --max-jobs 12 --max-jobs 1"
TORCH_BUILDS="build --no-link /nix/store/20-glue.drv^dev,out --max-jobs 12
build --out-link ${tmpdir}/roots/30-torch /nix/store/30-torch.drv^* --max-jobs 12 --max-jobs 1"

test_builds_each_heavy_alone_after_its_inputs() {
	write_plan
	run --max-jobs 12 >/dev/null 2>"${tmpdir}/stderr"
	[[ "$(<"${tmpdir}/stderr")" == "warning: unrelated /nix/store/1-noise.drv" ]] ||
		fail "evaluation warnings: $(<"${tmpdir}/stderr")"
	[[ "$(<"${tmpdir}/builds")" == "${DUCKDB_BUILDS}"$'\n'"${TORCH_BUILDS}" ]] ||
		fail "build order: $(<"${tmpdir}/builds")"
	[[ "$(<"${tmpdir}/plan")" == "/nix/store/40-system.drv" ]] || fail "the system derivation was not rooted"
	! grep -q noise "${tmpdir}/shown" || fail "a warning line was read as a planned build"
	pass
}

test_env_feature_marks_heavy() {
	write_plan
	local got
	got="$(jq '.derivations |= {"40-system.drv": (.["40-system.drv"] | .env.requiredSystemFeatures = "kvm big-parallel")}' \
		"${tmpdir}/derivations.json" | heavy_builds_select /dev/null)"
	[[ ${got} == "/nix/store/40-system.drv|" ]] || fail "env feature: [${got}]"
	pass
}

test_nothing_heavy_builds_nothing() {
	write_plan
	jq '.derivations |= {"20-glue.drv": .["20-glue.drv"]}' "${tmpdir}/derivations.json" >"${tmpdir}/light.json"
	mv "${tmpdir}/light.json" "${tmpdir}/derivations.json"
	run --max-jobs 12
	[[ ! -e ${tmpdir}/builds ]] || fail "a light plan started a build"
	: >"${tmpdir}/dry-run"
	run --max-jobs 12
	[[ ! -e ${tmpdir}/builds ]] || fail "an empty plan started a build"
	pass
}

test_failure_stops_unless_keep_going() {
	write_plan
	if (STUB_FAIL=10-duckdb.drv run --max-jobs 12) >/dev/null 2>&1; then
		fail "a failed heavy build returned success"
	fi
	! grep -q 30-torch "${tmpdir}/builds" || fail "the run went on after a failed heavy build"

	write_plan
	if STUB_FAIL=10-duckdb.drv run --max-jobs 12 --keep-going >/dev/null 2>&1; then
		fail "--keep-going hid a failed heavy build"
	fi
	grep -q 30-torch "${tmpdir}/builds" || fail "--keep-going skipped an independent heavy build"
	pass
}

test_keep_going_builds_all_but_dependents_of_a_failure() {
	write_plan
	# 6-tool is light and independent; everything else above duckdb needs it.
	sed -i 's|^  /nix/store/5-duckdb-src.drv$|&\n  /nix/store/6-tool.drv|' "${tmpdir}/dry-run"
	printf '/nix/store/%s.drv\n' 20-glue 30-torch 40-system >"${tmpdir}/referrers"
	if STUB_FAIL=10-duckdb.drv run --max-jobs 12 --keep-going >/dev/null 2>&1; then
		fail "--keep-going hid a failed heavy build"
	fi
	! grep -qE '20-glue|30-torch|40-system' "${tmpdir}/builds" ||
		fail "a dependent of a failed heavy build was attempted: $(<"${tmpdir}/builds")"
	[[ "$(tail -n 3 "${tmpdir}/builds")" == "build --no-link --stdin --max-jobs 12 --keep-going
/nix/store/5-duckdb-src.drv^*
/nix/store/6-tool.drv^*" ]] || fail "the independent rest was not built: $(<"${tmpdir}/builds")"

	write_plan
	run --max-jobs 12 --keep-going >/dev/null 2>&1 || fail "--keep-going failed without a failure"
	grep -q 30-torch "${tmpdir}/builds" || fail "a dependent was skipped without a failure"
	! grep -q -- --stdin "${tmpdir}/builds" || fail "the rest was built here without a failure"
	pass
}

test_unreadable_plan_fails() {
	write_plan
	if STUB_DRY_RUN_STATUS=1 run >/dev/null 2>&1; then
		fail "a failed dry run returned success"
	fi
	printf '5 things will be built: a b c\n' >"${tmpdir}/dry-run"
	if run >/dev/null 2>&1; then
		fail "an unknown dry-run format returned success"
	fi

	write_plan
	if STUB_SHOW_FAILS=1 run >/dev/null 2>&1; then
		fail "a failed nix derivation show returned success"
	fi
	[[ ! -e ${tmpdir}/builds ]] || fail "a build started without the derivations"
	pass
}

test_builds_each_heavy_alone_after_its_inputs
test_env_feature_marks_heavy
test_nothing_heavy_builds_nothing
test_failure_stops_unless_keep_going
test_keep_going_builds_all_but_dependents_of_a_failure
test_unreadable_plan_fails

expected="$(declare -F | grep -c ' test_')"
[[ ${tests_passed} -eq ${expected} ]] || fail "${tests_passed} of ${expected} tests ran"
printf '%d passed\n' "${tests_passed}"
