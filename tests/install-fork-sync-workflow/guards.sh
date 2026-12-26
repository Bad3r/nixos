#!/usr/bin/env bash
# shellcheck shell=bash
# Exercises scripts/install-fork-sync-workflow.sh against local bare git remotes
# and stubbed gh/sleep binaries. A tiny git shim overrides only
# `remote get-url origin` when FAKE_ORIGIN_URL is set so real git handles
# rev-parse, fetch, merge, add, commit, diff, and push while GitHub URL parsing is
# still tested across https://, ssh://, and SCP forms.
set -euo pipefail
export LC_ALL=C
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="${SCRIPT_DIR}/../../scripts/install-fork-sync-workflow.sh"

if [[ ! -x ${SUT} ]]; then
	printf 'guards.sh: SUT not executable at %s\n' "${SUT}" >&2
	exit 2
fi

FIXTURE_SHELL="$(command -v bash)"
REAL_GIT="$(command -v git)"
TMP_SANDBOX="$(mktemp -d)"
trap 'rm -rf "${TMP_SANDBOX}"' EXIT

BIN_DIR="${TMP_SANDBOX}/bin"
mkdir -p "${BIN_DIR}"

cat >"${BIN_DIR}/sleep" <<EOF_SLEEP
#!${FIXTURE_SHELL}
exit 0
EOF_SLEEP
chmod +x "${BIN_DIR}/sleep"

cat >"${BIN_DIR}/git" <<EOF_GIT
#!${FIXTURE_SHELL}
if [[ -n \${FAKE_ORIGIN_URL:-} && " \$* " == *" remote get-url origin " ]]; then
	printf '%s\n' "\${FAKE_ORIGIN_URL}"
	exit 0
fi
if [[ " \$* " == *" push origin "* ]]; then
	printf 'git push\n' >>"\${GH_LOG}"
fi
exec "${REAL_GIT}" "\$@"
EOF_GIT
chmod +x "${BIN_DIR}/git"

cat >"${BIN_DIR}/gh" <<EOF_GH
#!${FIXTURE_SHELL}
EOF_GH
cat >>"${BIN_DIR}/gh" <<'EOF_GH'
set -euo pipefail
printf '%s\n' "$*" >>"${GH_LOG}"

if [[ ${1:-} == "api" ]]; then
	shift
	method="GET"
	jq_expr=""
	endpoint=""
	while [[ $# -gt 0 ]]; do
		case "$1" in
		--method)
			method="$2"
			shift 2
			;;
		--jq)
			jq_expr="$2"
			shift 2
			;;
		-F | -f)
			shift 2
			;;
		*)
			endpoint="$1"
			shift
			;;
		esac
	done
	case "${method} ${endpoint}" in
	"GET repos/"*"/actions/permissions")
		if [[ ${GH_ACTIONS_ENABLED:-true} == "unreadable" ]]; then
			printf 'stub gh: HTTP 502\n' >&2
			exit 1
		fi
		printf '%s\n' "${GH_ACTIONS_ENABLED:-true}"
		;;
	"PUT repos/"*"/actions/permissions")
		printf 'enabled\n'
		;;
	"DELETE repos/"*"/automated-security-fixes")
		exit 0
		;;
	"GET repos/"*)
		if [[ ${jq_expr} == *".parent.full_name"* ]]; then
			printf '%s\n' "${GH_PARENT:-}"
		elif [[ ${jq_expr} == *".default_branch"* ]]; then
			printf '%s\n' "${GH_DEFAULT_BRANCH:-main}"
		else
			printf 'stub gh: unexpected api jq: %s\n' "${jq_expr}" >&2
			exit 64
		fi
		;;
	*)
		printf 'stub gh: unexpected api call: %s %s\n' "${method}" "${endpoint}" >&2
		exit 64
		;;
	esac
	exit 0
fi

if [[ ${1:-} == "workflow" ]]; then
	sub="${2:-}"
	shift 2 || true
	case "${sub}" in
	list)
		jq_expr=""
		while [[ $# -gt 0 ]]; do
			case "$1" in
			--jq)
				jq_expr="$2"
				shift 2
				;;
			-R | --json)
				shift 2
				;;
			*)
				shift
				;;
			esac
		done
		jq -r "${jq_expr}" "${GH_WORKFLOWS_JSON}"
		;;
	disable)
		jq --argjson id "$1" 'map(if .id == $id then .state = "disabled_manually" else . end)' \
			"${GH_WORKFLOWS_JSON}" >"${GH_WORKFLOWS_JSON}.new"
		mv "${GH_WORKFLOWS_JSON}.new" "${GH_WORKFLOWS_JSON}"
		exit 0
		;;
	run)
		count=0
		if [[ -f ${GH_DISPATCH_COUNT_FILE} ]]; then
			count="$(<"${GH_DISPATCH_COUNT_FILE}")"
		fi
		count=$((count + 1))
		printf '%s\n' "${count}" >"${GH_DISPATCH_COUNT_FILE}"
		if [[ ${count} -le ${GH_DISPATCH_FAIL_COUNT:-0} ]]; then
			exit 1
		fi
		exit 0
		;;
	*)
		printf 'stub gh: unexpected workflow subcommand: %s\n' "${sub}" >&2
		exit 64
		;;
	esac
	exit 0
fi

printf 'stub gh: unexpected command: %s\n' "$*" >&2
exit 64
EOF_GH
chmod +x "${BIN_DIR}/gh"

export PATH="${BIN_DIR}:${PATH}"

tests_passed=0
tests_ran=()

pass() {
	tests_passed=$((tests_passed + 1))
	tests_ran+=("${FUNCNAME[1]}")
}

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}

reset_gh() {
	local name="$1"
	local dir="${TMP_SANDBOX}/gh-${name}"
	rm -rf "${dir}"
	mkdir -p "${dir}"
	export GH_LOG="${dir}/calls.log"
	export GH_WORKFLOWS_JSON="${dir}/workflows.json"
	export GH_DISPATCH_COUNT_FILE="${dir}/dispatch.count"
	export GH_PARENT="Upstream/fork-a"
	export GH_DEFAULT_BRANCH="main"
	export GH_ACTIONS_ENABLED="true"
	export GH_DISPATCH_FAIL_COUNT="0"
	: >"${GH_LOG}"
	printf '[]\n' >"${GH_WORKFLOWS_JSON}"
}

make_clone_and_bare() {
	local name="$1" branch="${2:-main}"
	BARE_REPO="${TMP_SANDBOX}/bare-${name}.git"
	CLONE_DIR="${TMP_SANDBOX}/clone-${name}"
	"${REAL_GIT}" init -q --bare -b "${branch}" "${BARE_REPO}"
	"${REAL_GIT}" clone -q "${BARE_REPO}" "${CLONE_DIR}"
	"${REAL_GIT}" -C "${CLONE_DIR}" symbolic-ref HEAD "refs/heads/${branch}"
	"${REAL_GIT}" -C "${CLONE_DIR}" config user.name "Test User"
	"${REAL_GIT}" -C "${CLONE_DIR}" config user.email test@example.invalid
	"${REAL_GIT}" -C "${CLONE_DIR}" config commit.gpgsign false
	printf 'init\n' >"${CLONE_DIR}/README.md"
	"${REAL_GIT}" -C "${CLONE_DIR}" add README.md
	"${REAL_GIT}" -C "${CLONE_DIR}" commit -q -m "initial commit"
	"${REAL_GIT}" -C "${CLONE_DIR}" push -q -u origin "${branch}"
}

run_sut() {
	local out="$1" err="$2"
	shift 2
	sut_rc=0
	"${SUT}" "$@" >"${out}" 2>"${err}" || sut_rc=$?
}

assert_rc() {
	local label="$1" want="$2" err_file="$3"
	if [[ ${sut_rc} -ne ${want} ]]; then
		cat "${err_file}" >&2 || true
		fail "${label}: expected exit ${want}, got ${sut_rc}"
	fi
}

assert_contains() {
	local label="$1" file="$2" needle="$3"
	if ! grep -qF -- "${needle}" "${file}"; then
		cat "${file}" >&2 || true
		fail "${label}: expected ${file} to contain: ${needle}"
	fi
}

assert_not_contains() {
	local label="$1" file="$2" needle="$3"
	if grep -qF -- "${needle}" "${file}"; then
		cat "${file}" >&2 || true
		fail "${label}: expected ${file} not to contain: ${needle}"
	fi
}

test_usage_and_arg_validation() {
	local out="${TMP_SANDBOX}/u.out" err="${TMP_SANDBOX}/u.err"
	reset_gh usage

	run_sut "${out}" "${err}"
	assert_rc "0 args" 2 "${err}"
	assert_contains "0 args usage" "${err}" "usage:"

	run_sut "${out}" "${err}" a b
	assert_rc "2 args" 2 "${err}"

	run_sut "${out}" "${err}" --help
	assert_rc "--help" 0 "${err}"
	assert_contains "--help usage" "${out}" "usage:"

	pass
}

test_git_preconditions() {
	local out="${TMP_SANDBOX}/g.out" err="${TMP_SANDBOX}/g.err"
	reset_gh gitpre
	unset FAKE_ORIGIN_URL || true

	local not_git="${TMP_SANDBOX}/not-a-repo"
	mkdir -p "${not_git}"
	run_sut "${out}" "${err}" "${not_git}"
	assert_rc "not a git repo" 1 "${err}"
	assert_contains "not a git repo" "${err}" "not a git worktree"

	make_clone_and_bare detached
	"${REAL_GIT}" -C "${CLONE_DIR}" checkout -q --detach HEAD
	run_sut "${out}" "${err}" "${CLONE_DIR}"
	assert_rc "detached HEAD" 1 "${err}"
	assert_contains "detached HEAD" "${err}" "not on a branch"

	make_clone_and_bare noremote
	"${REAL_GIT}" -C "${CLONE_DIR}" remote remove origin
	run_sut "${out}" "${err}" "${CLONE_DIR}"
	assert_rc "missing origin" 1 "${err}"
	assert_contains "missing origin" "${err}" "no origin remote found"

	make_clone_and_bare nongh
	export FAKE_ORIGIN_URL="https://gitlab.com/other/repo.git"
	run_sut "${out}" "${err}" "${CLONE_DIR}"
	assert_rc "non-GitHub origin" 1 "${err}"
	assert_contains "non-GitHub origin" "${err}" "origin is not a GitHub repository"
	unset FAKE_ORIGIN_URL

	pass
}

assert_no_remote_changes() {
	local clone="$1" remote="$2" log="$3"
	if grep -Eq '^(workflow (disable|enable|run) |api .*--method (PUT|PATCH|POST|DELETE) )' "${log}"; then
		fail "guard allowed a GitHub write: $(cat "${log}")"
	fi
	[[ ! -e "${clone}/.github/workflows/sync-upstream.yml" ]] || fail "guard changed the clone"
	[[ "$(git --git-dir="${remote}" rev-list --count --all)" == 1 ]] || fail "guard changed the remote"
}

test_fork_and_branch_guards() {
	local out="${TMP_SANDBOX}/fg.out" err="${TMP_SANDBOX}/fg.err"
	make_clone_and_bare guards
	export FAKE_ORIGIN_URL="https://github.com/Bad3r/fork-a.git"

	reset_gh nofork
	export GH_ACTIONS_ENABLED="false"
	export GH_PARENT=""
	run_sut "${out}" "${err}" "${CLONE_DIR}"
	assert_rc "no fork parent" 1 "${err}"
	assert_contains "no fork parent" "${err}" "no fork parent"
	assert_no_remote_changes "${CLONE_DIR}" "${BARE_REPO}" "${GH_LOG}"

	reset_gh wrongbranch
	export GH_ACTIONS_ENABLED="false"
	"${REAL_GIT}" -C "${CLONE_DIR}" checkout -q -b feature
	export GH_PARENT="Upstream/fork-a"
	export GH_DEFAULT_BRANCH="main"
	run_sut "${out}" "${err}" "${CLONE_DIR}"
	assert_rc "non-default branch" 1 "${err}"
	assert_contains "non-default branch" "${err}" "is not the default branch main"
	assert_no_remote_changes "${CLONE_DIR}" "${BARE_REPO}" "${GH_LOG}"
	unset FAKE_ORIGIN_URL

	pass
}

test_url_formats_normalized() {
	local out="${TMP_SANDBOX}/url.out" err="${TMP_SANDBOX}/url.err"
	local url idx=0
	for url in \
		"https://github.com/Bad3r/fork-a.git" \
		"ssh://git@github.com/Bad3r/fork-a.git" \
		"git@github.com:Bad3r/fork-a"; do
		idx=$((idx + 1))
		reset_gh "url-${idx}"
		export GH_DEFAULT_BRANCH=nixpkgs-unstable
		make_clone_and_bare "url-${idx}" "${GH_DEFAULT_BRANCH}"
		export FAKE_ORIGIN_URL="${url}"
		run_sut "${out}" "${err}" "${CLONE_DIR}"
		assert_rc "url ${url}" 0 "${err}"
		assert_contains "normalized repo for ${url}" "${GH_LOG}" "api repos/Bad3r/fork-a --jq"
		assert_contains "dispatched for ${url}" "${GH_LOG}" "workflow run sync-upstream.yml -R Bad3r/fork-a --ref ${GH_DEFAULT_BRANCH}"
	done
	unset FAKE_ORIGIN_URL

	pass
}

test_installs_workflow_pushes_and_applies_hygiene() {
	local out="${TMP_SANDBOX}/inst.out" err="${TMP_SANDBOX}/inst.err"
	reset_gh install
	make_clone_and_bare install
	export FAKE_ORIGIN_URL="https://github.com/Bad3r/fork-a.git"
	export GH_ACTIONS_ENABLED="false"
	cat >"${GH_WORKFLOWS_JSON}" <<'EOF_WF'
[
  {"id": 1, "name": "Sync Fork With Upstream", "state": "active", "path": ".github/workflows/sync-upstream.yml"},
  {"id": 2, "name": "GitHub Pages", "state": "active", "path": ".github/workflows/pages.yml"},
  {"id": 3, "name": "Old Disabled", "state": "disabled_manually", "path": ".github/workflows/old.yml"},
  {"id": 4, "name": "Dependabot Updates", "state": "active", "path": "dynamic/dependabot/dependabot-updates"}
]
EOF_WF

	run_sut "${out}" "${err}" "${CLONE_DIR}"
	assert_rc "install workflow" 0 "${err}"
	assert_contains "enabled actions stdout" "${out}" "Enabled GitHub Actions on Bad3r/fork-a"
	assert_contains "actions PUT call" "${GH_LOG}" "api --method PUT repos/Bad3r/fork-a/actions/permissions -F enabled=true"
	assert_contains "disabled pages workflow" "${GH_LOG}" "workflow disable 2 -R Bad3r/fork-a"
	local order
	order="$(grep -E '^(git push|workflow disable 2|api --method PUT)' "${GH_LOG}" | cut -d ' ' -f 1,2 | paste -sd,)"
	[[ ${order} == 'api --method,workflow disable,git push' ]] || fail "inherited workflow disabled after the push: ${order}"
	assert_not_contains "kept sync-upstream active" "${GH_LOG}" "workflow disable 1"
	assert_not_contains "skipped already disabled" "${GH_LOG}" "workflow disable 3"
	assert_not_contains "skipped dynamic workflow" "${GH_LOG}" "workflow disable 4"
	assert_contains "disabled dependabot" "${GH_LOG}" "api --method DELETE repos/Bad3r/fork-a/automated-security-fixes"
	assert_contains "dispatched run" "${GH_LOG}" "workflow run sync-upstream.yml -R Bad3r/fork-a --ref main"

	local remote_wf="${TMP_SANDBOX}/remote-sync.yml"
	"${REAL_GIT}" --git-dir="${BARE_REPO}" show main:.github/workflows/sync-upstream.yml >"${remote_wf}"
	assert_contains "workflow cron" "${remote_wf}" 'cron: "17 */8 * * *"'
	# shellcheck disable=SC2016 # Match literal workflow expression text.
	assert_contains "workflow merge-upstream" "${remote_wf}" 'POST "repos/${REPO}/merge-upstream"'

	local before_count after_count
	before_count="$("${REAL_GIT}" --git-dir="${BARE_REPO}" rev-list --count main)"
	reset_gh rerun
	export GH_ACTIONS_ENABLED="true"
	run_sut "${out}" "${err}" "${CLONE_DIR}"
	assert_rc "idempotent rerun" 0 "${err}"
	assert_contains "already current" "${out}" "already current on Bad3r/fork-a:main"
	assert_not_contains "no PUT when enabled" "${GH_LOG}" "PUT "
	after_count="$("${REAL_GIT}" --git-dir="${BARE_REPO}" rev-list --count main)"
	[[ ${before_count} -eq ${after_count} ]] || fail "idempotent rerun created a commit (${before_count} -> ${after_count})"
	unset FAKE_ORIGIN_URL

	pass
}

test_unreadable_actions_settings_change_nothing() {
	local out="${TMP_SANDBOX}/unread.out" err="${TMP_SANDBOX}/unread.err"
	reset_gh unread
	make_clone_and_bare unread
	export FAKE_ORIGIN_URL="https://github.com/Bad3r/fork-a.git"
	export GH_ACTIONS_ENABLED="unreadable"

	run_sut "${out}" "${err}" "${CLONE_DIR}"
	assert_rc "unreadable settings" 1 "${err}"
	assert_no_remote_changes "${CLONE_DIR}" "${BARE_REPO}" "${GH_LOG}"
	unset FAKE_ORIGIN_URL

	pass
}

test_dispatch_retry_exhaustion_fails() {
	local out="${TMP_SANDBOX}/retry.out" err="${TMP_SANDBOX}/retry.err"
	reset_gh retry
	make_clone_and_bare retry
	export FAKE_ORIGIN_URL="https://github.com/Bad3r/fork-a.git"
	export GH_DISPATCH_FAIL_COUNT="5"

	run_sut "${out}" "${err}" "${CLONE_DIR}"
	assert_rc "dispatch exhaustion" 1 "${err}"
	assert_contains "dispatch error" "${err}" "was pushed but could not be dispatched"
	local attempts
	attempts="$(grep -c '^workflow run sync-upstream.yml' "${GH_LOG}")"
	[[ ${attempts} -eq 5 ]] || fail "expected 5 dispatch attempts, got ${attempts}"
	unset FAKE_ORIGIN_URL

	pass
}

test_usage_and_arg_validation
test_git_preconditions
test_fork_and_branch_guards
test_url_formats_normalized
test_installs_workflow_pushes_and_applies_hygiene
test_unreadable_actions_settings_change_nothing
test_dispatch_retry_exhaustion_fails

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
	printf 'guards.sh: defined but never reached pass: %s\n' "${missing[*]}" >&2
	printf 'guards.sh: add it to the invocation list above, or delete it.\n' >&2
	exit 1
fi

printf '%d passed\n' "${tests_passed}"
