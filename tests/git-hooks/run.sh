#!/usr/bin/env bash
# Tests scripts/hooks/git/pre-commit, also as pre-push, with a stand-in for nix
# whose git-hooks package logs its call and fails when a staged file says so.
set -euo pipefail
export LC_ALL=C

sut="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/scripts/hooks/git/pre-commit"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
export GIT_CONFIG_GLOBAL="${tmp}/gitconfig" GIT_CONFIG_SYSTEM=/dev/null LOG="${tmp}/log"
git config --global user.name test
git config --global user.email test@example.invalid
git config --global init.defaultBranch main

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	cat "${tmp}/err" >&2 || true
	exit 1
}
builds() { grep -c '^build' "${LOG}" || true; }

mkdir "${tmp}/bin"
cat >"${tmp}/bin/nix" <<EOF_NIX
#!${BASH}
[[ -z \${GIT_INDEX_FILE-}\${GIT_DIR-} ]] || { echo "git variables reached nix" >&2; exit 1; }
while [[ \$1 != --out-link ]]; do shift; done
source_dir=\${3#path:}
echo "build \$(cat "\${source_dir%#*}/flake.nix")" >>"${LOG}"
grep -q broken "\${source_dir%#*}/flake.nix" && exit 1
ln -sfn "${tmp}/tools" "\$2"
EOF_NIX
mkdir -p "${tmp}/tools/bin"
cat >"${tmp}/tools/bin/git-hooks" <<EOF_TOOLS
#!${BASH}
echo "run \$*" >>"${LOG}"
[[ \$1 != pre-push ]] || cat >>"${LOG}"
! git grep -q --cached reject
EOF_TOOLS
chmod +x "${tmp}/bin/nix" "${tmp}/tools/bin/git-hooks"
export PATH="${tmp}/bin:${PATH}"

repo="${tmp}/repo"
git init -q "${repo}"
mkdir -p "${repo}/scripts/hooks/git"
# The build sandbox has no /usr/bin/env.
sed "1s|.*|#!${BASH}|" "${sut}" >"${repo}/scripts/hooks/git/pre-commit"
chmod +x "${repo}/scripts/hooks/git/pre-commit"
ln -s pre-commit "${repo}/scripts/hooks/git/pre-push"
echo one >"${repo}/flake.nix"
git -C "${repo}" add .
git -C "${repo}" config core.hooksPath scripts/hooks/git

commit() { git -C "$1" commit -qm test "${@:2}" >"${tmp}/err" 2>&1; }

commit "${repo}" || fail "a good commit was refused"
[[ "$(builds)" == 1 ]] || fail "the tools were not built once"

echo reject >"${repo}/file"
git -C "${repo}" add file
! commit "${repo}" || fail "a commit that the hooks reject went through"
[[ "$(builds)" == 1 ]] || fail "the tools were built again without a changed source"

echo fine >"${repo}/file"
echo unstaged >"${repo}/flake.nix"
git -C "${repo}" add file
commit "${repo}" || fail "a commit beside unstaged changes was refused"
[[ "$(builds)" == 1 ]] || fail "an unstaged change reached the tools"
commit "${repo}" -a || fail "commit -a was refused"
grep -qx 'build unstaged' "${LOG}" || fail "a changed source did not rebuild the tools"

git -C "${repo}" worktree add -q "${tmp}/worktree" -b other
echo reject >"${tmp}/worktree/file"
! commit "${tmp}/worktree" -a || fail "a linked worktree ran no hooks"
[[ "$(builds)" == 2 ]] || fail "a linked worktree did not share the tools"

git init -q --bare "${tmp}/remote"
git -C "${repo}" push -q "${tmp}/remote" main 2>"${tmp}/err" || fail "a good push was refused"
grep -qxF "run pre-push ${tmp}/remote ${tmp}/remote" "${LOG}" || fail "pre-push lost its arguments"
grep -q '^refs/heads/main ' "${LOG}" || fail "pre-push lost its input"

git clone -q --depth 1 "file://${tmp}/remote" "${tmp}/shallow"
git -C "${tmp}/shallow" config core.hooksPath scripts/hooks/git
git -C "${tmp}/shallow" push -q origin main:copy 2>"${tmp}/err" || fail "a push from a shallow clone was refused"
[[ "$(git -C "${tmp}/shallow" rev-parse --is-shallow-repository)" == false ]] || fail "a push left the clone shallow"

echo broken >"${repo}/flake.nix"
! commit "${repo}" -a || fail "a commit went through without tools"
grep -q 'did not build; nothing was checked' "${tmp}/err" || fail "a failed build is not explained"

# Everything the hook needs up to the lookup, and no nix.
mkdir "${tmp}/no-nix"
for tool in git cat; do ln -s "$(command -v "${tool}")" "${tmp}/no-nix/${tool}"; done
if [[ ! -e /nix/var/nix/profiles/default/bin/nix ]]; then
	! PATH="${tmp}/no-nix" commit "${repo}" -a || fail "a commit went through without nix"
	grep -q 'need Nix, which is not installed' "${tmp}/err" || fail "missing nix is not explained"
fi

echo "git-hooks: all tests passed"
