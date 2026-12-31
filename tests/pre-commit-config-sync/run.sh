#!/usr/bin/env bash
# Tests modules/meta/hooks/_pre-commit-config-sync.sh with a stand-in for
# `nix develop` and for the two sync scripts that the devshell runs.
set -euo pipefail
export LC_ALL=C

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
sut="${root}/modules/meta/hooks/_pre-commit-config-sync.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
export HOME="${tmp}/home" TMPDIR="${tmp}/tmp"
mkdir -p "${HOME}" "${TMPDIR}" "${tmp}/bin"

# The build sandbox has no /usr/bin/env.
cat >"${tmp}/bin/nix" <<STUB
#!${BASH}
# Like the real one, exits 0 whatever the shellHook does.
scripts/hooks/sync-pre-commit-hooks.sh || true
STUB
chmod +x "${tmp}/bin/nix"
export PATH="${tmp}/bin:${PATH}"

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	cat "${tmp}/err" >&2
	exit 1
}

# Makes a repo whose sync script runs the given line.
make_repo() {
	repo="${tmp}/$1"
	mkdir -p "${repo}/scripts/hooks"
	git -C "${repo}" init -q
	echo old >"${repo}/scripts/hooks/pre-commit-config.yaml"
	printf '#!%s\n%s\n' "${BASH}" "$2" >"${repo}/scripts/hooks/sync-pre-commit-hooks.sh"
	printf '#!%s\n%s\n' "${BASH}" "${3:-true}" >"${repo}/scripts/hooks/install-git-hooks.sh"
	chmod +x "${repo}"/scripts/hooks/*.sh
}

run_hook() {
	rc=0
	(cd "${repo}" && bash "${sut}") >"${tmp}/err" 2>&1 || rc=$?
}

make_repo current true
run_hook
[[ ${rc} -eq 0 ]] || fail "current hooks must pass, got ${rc}"

make_repo stale 'echo new >scripts/hooks/pre-commit-config.yaml'
run_hook
[[ ${rc} -eq 1 ]] || fail "a refreshed config must stop the commit, got ${rc}"
grep -qF "refreshed: ${repo}/scripts/hooks/pre-commit-config.yaml" "${tmp}/err" || fail "the refreshed file is not named"

make_repo other-worktree 'echo new >.git/hooks/pre-commit-config.yaml'
run_hook
[[ ${rc} -eq 0 ]] || fail "a fallback config from another worktree must not stop the commit, got ${rc}"

make_repo sync-fails 'echo sync broke >&2; exit 1'
run_hook
[[ ${rc} -eq 1 ]] || fail "a failing sync script must stop the commit, got ${rc}"
grep -qF 'sync broke' "${tmp}/err" || fail "the sync script's error is not shown"

make_repo install-fails true 'echo install broke >&2; exit 1'
run_hook
[[ ${rc} -eq 1 ]] || fail "a failing install script must stop the commit, got ${rc}"
grep -qF 'install broke' "${tmp}/err" || fail "the install script's error is not shown"

echo "5 passed"
