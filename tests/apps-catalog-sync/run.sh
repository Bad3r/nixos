#!/usr/bin/env bash
# Tests modules/meta/hooks/_apps-catalog-sync.sh in small fixture repos.
set -euo pipefail
export LC_ALL=C

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
sut="${root}/modules/meta/hooks/_apps-catalog-sync.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
export HOME="${tmp}/home" GIT_CONFIG_GLOBAL="${tmp}/gitconfig" GIT_CONFIG_NOSYSTEM=1
mkdir -p "${HOME}"
git config --global user.email test@example.invalid
git config --global user.name "Test User"
unset PRE_COMMIT_FROM_REF PRE_COMMIT_TO_REF

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	cat "${tmp}/err" >&2
	exit 1
}

add_app() {
	printf '{ flake.nixosModules.apps.%s = { }; }\n' "$1" >"${repo}/modules/apps/$1.nix"
}

commit() {
	git -C "${repo}" add -A
	git -C "${repo}" commit -qm change
}

# Makes a repo with the apps go and svgo and the browser moz, all in the catalog.
make_repo() {
	repo="${tmp}/$1"
	mkdir -p "${repo}/modules/apps" "${repo}/modules/browsers/moz" "${repo}/modules/hosts/common"
	git -C "${repo}" init -q -b main
	add_app go
	add_app svgo
	echo '{ }' >"${repo}/modules/browsers/moz/apps.nix"
	printf '  %s.extended.enable = false;\n' svgo go moz >"${repo}/modules/hosts/common/apps-enable.nix"
	commit
}

run_hook() {
	rc=0
	(cd "${repo}" && bash "${sut}") >"${tmp}/err" 2>&1 || rc=$?
}

# Runs the hook the way a push of the last commit does.
run_push() {
	PRE_COMMIT_FROM_REF=HEAD~1 PRE_COMMIT_TO_REF=HEAD run_hook
}

make_repo in-sync
run_hook
[[ ${rc} -eq 0 ]] || fail "a catalog in sync must pass, got ${rc}"

make_repo missing
add_app new
commit
run_push
[[ ${rc} -eq 1 ]] || fail "an app without a row must fail, got ${rc}"
grep -qF 'new.extended.enable' "${tmp}/err" || fail "the missing row is not named"

make_repo untracked
add_app draft
mkdir "${repo}/modules/hosts/draft"
printf 'appEnable = {\n  gone = true;\n};\n' >"${repo}/modules/hosts/draft/apps-enable.nix"
run_hook
[[ ${rc} -eq 0 ]] || fail "untracked app modules and catalogs must not count, got ${rc}"

make_repo deleted
rm "${repo}/modules/apps/go.nix" "${repo}/modules/browsers/moz/apps.nix"
run_hook
[[ ${rc} -eq 1 ]] || fail "deleted modules must fail before they are staged, got ${rc}"
grep -qxF '  go (line 2)' "${tmp}/err" || fail "the deleted app's row is not named"
grep -qxF '  moz (line 3)' "${tmp}/err" || fail "the deleted browser's row is not named"
if grep -qF 'svgo' "${tmp}/err"; then fail "an app that still exists is named"; fi

make_repo disabled-app
git -C "${repo}" mv modules/apps/go.nix modules/apps/_go.nix
commit
run_push
[[ ${rc} -eq 1 ]] || fail "an app moved to a _ path must fail, got ${rc}"
grep -qxF '  go (line 2)' "${tmp}/err" || fail "the stale row must have its own line number only"

make_repo disabled-browser
git -C "${repo}" mv modules/browsers/moz modules/browsers/_moz
commit
run_push
[[ ${rc} -eq 1 ]] || fail "a browser moved to a _ path must fail, got ${rc}"
grep -qxF '  moz (line 3)' "${tmp}/err" || fail "the stale browser row is not named"

echo "6 passed"
