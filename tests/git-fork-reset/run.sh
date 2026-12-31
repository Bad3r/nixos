#!/usr/bin/env bash
set -euo pipefail

# Resets a clone with an origin and an upstream repository, with the real Git.
script=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/modules/apps/_git-fork-reset.sh
test_root=$(mktemp -d)
trap 'chmod -R u+w "$test_root"; rm -r "$test_root"' EXIT
export HOME=$test_root GIT_CONFIG_GLOBAL=$test_root/gitconfig GIT_CONFIG_NOSYSTEM=1
git config --global user.name test
git config --global user.email test@example.invalid
git config --global init.defaultBranch main

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	cat "$test_root/output" >&2 || true
	exit 1
}

commit() {
	git -C "$1" commit -q --allow-empty -m "$2"
}

# A fork with one own commit. Another clone moves origin behind its back.
setup() {
	rm -rf "$test_root/work"
	mkdir "$test_root/work"
	cd "$test_root/work"
	git init -q seed
	echo '*.tmp' >seed/.gitignore
	echo '/cache/' >>seed/.gitignore
	echo base >seed/file
	git -C seed add .
	commit seed base
	git clone -q --bare seed upstream.git
	git clone -q --bare seed origin.git
	git clone -q origin.git fork
	git clone -q origin.git other
	commit seed 'new upstream commit'
	git -C seed push -q ../upstream.git main
	commit fork 'own commit'
	cd fork
}

reset() {
	local expected=$1 status=0
	shift
	bash -euo pipefail "$script" "$@" >"$test_root/output" 2>&1 </dev/null || status=$?
	[[ $status == "$expected" ]] || fail "expected status $expected, got $status: $*"
}

at_upstream() {
	[[ $(git rev-parse "$1") == $(git -C ../upstream.git rev-parse main) ]]
}

setup
reset 128 --upstream "file://$PWD/../missing.git" --yes
reset 1 --upstream "file://$PWD/../upstream.git"
grep -Fq 'pass --yes to confirm' "$test_root/output" || fail 'the reset did not ask first'
if git remote get-url upstream >/dev/null 2>&1; then fail 'a run without a reset left its remote'; fi
reset 0 --upstream "file://$PWD/../upstream.git" --yes
at_upstream HEAD || fail 'the branch was not reset'
git remote get-url upstream >/dev/null || fail 'the remote was not kept after the reset'
printf 'PASS a new remote stays only after a reset\n'

setup
git remote add upstream ../upstream.git
commit ../other 'commit from the workflow'
git -C ../other push -q origin main
reset 1
grep -Fq 'does not have, removed by the reset: 2' "$test_root/output" || fail 'the removed commits were not counted'
for subject in 'own commit' 'commit from the workflow'; do
	grep -Fq "$subject" "$test_root/output" || fail "the removed commit was not listed: $subject"
done
reset 0 --yes
at_upstream HEAD || fail 'the branch was not reset'
[[ $(git -C ../origin.git rev-parse main) == $(git rev-parse HEAD) ]] || fail 'origin was not updated'
printf 'PASS a moved origin is listed and replaced\n'

setup
git remote add upstream ../upstream.git
git fetch -q upstream
git merge -q --no-edit upstream/main
reset 1
grep -Fq 'removed by the reset: 1' "$test_root/output" || fail 'a merge counted as an own commit'
grep -Fq 'own commit' "$test_root/output" || fail 'the own commit below a merge was not listed'
printf 'PASS merges are not listed as own commits\n'

setup
git remote add upstream ../upstream.git
git -C ../origin.git update-ref -d refs/heads/main
reset 0 --yes
[[ $(git -C ../origin.git rev-parse main) == $(git rev-parse HEAD) ]] || fail 'the missing origin branch was not created'
printf 'PASS a branch that origin does not have is pushed\n'

# Git runs the hook during the fetch, after the first look at the files.
setup
git remote add upstream ../upstream.git
printf '#!%s\necho edited >"%s/file"\n' "$(command -v bash)" "$PWD" >.git/hooks/reference-transaction
chmod +x .git/hooks/reference-transaction
reset 0 --yes --no-push
rm .git/hooks/reference-transaction
[[ $(git show 'stash@{0}:file') == edited ]] || fail 'an edit during the fetch was not stashed'
printf 'PASS an edit during the fetch is stashed\n'

# The same way, a commit appears during the fetch of origin.
setup
git remote add upstream ../upstream.git
cat >.git/hooks/reference-transaction <<EOF
#!$(command -v bash)
if [[ \$1 == committed && ! -e "$test_root/work/late" ]] && grep -q refs/remotes/origin/ ; then
	touch "$test_root/work/late"
	git commit -q --allow-empty -m late
fi
EOF
chmod +x .git/hooks/reference-transaction
commit ../other 'commit from the workflow'
git -C ../other push -q origin main
reset 1 --yes
rm .git/hooks/reference-transaction
[[ $(git log -1 --format=%s) == late ]] || fail 'a commit made during the run was removed'
printf 'PASS a commit made during the run stops the reset\n'

setup
git remote add upstream ../upstream.git
mkdir cache
reset 0 --yes --no-push
at_upstream HEAD || fail 'an empty ignored directory stopped the reset'
echo keep >note.tmp
reset 0 --yes --no-push
[[ $(git show 'stash@{0}^3:note.tmp') == keep ]] || fail 'an ignored file was not stashed'
printf 'PASS an empty ignored directory needs no stash, an ignored file does\n'
