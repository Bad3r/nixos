#!/usr/bin/env bash
set -euo pipefail

# Runs the cleanup against throwaway folders in place of the ones Codex can write to.
TEST_ROOT=$(mktemp -d)
export TEST_ROOT
pid=
sandbox=
codex=
trap 'for pid in $sandbox $codex; do kill "$pid"; done; rm -r "$TEST_ROOT"' EXIT

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

mkdir -p "$TEST_ROOT"/{leftover,new,repository,linked,mounted,target}/.git "$TEST_ROOT/none"
echo 'ref: refs/heads/main' >"$TEST_ROOT/repository/.git/HEAD"
rmdir "$TEST_ROOT/linked/.git"
ln -s "$TEST_ROOT/target/.git" "$TEST_ROOT/linked/.git"
touch -d '1 hour ago' "$TEST_ROOT"/{leftover,repository,mounted,target}/.git

# Holds a mount on the folder in a namespace of its own, as the Codex sandbox does.
if unshare -rm true 2>/dev/null; then
	# shellcheck disable=SC2016 # Expanded by the inner shell.
	exec {ready}< <(exec unshare -rm bash -c \
		'mount -t tmpfs tmpfs "$TEST_ROOT/mounted/.git" && echo mounted && exec sleep 600')
	sandbox=$!
	read -r -u "$ready" state || fail 'the test could not mount a folder'
	[[ $state == mounted ]] || fail "unexpected output: $state"
fi

# The kernel names a process after its file.
cp "$BASH" "$TEST_ROOT/codex"
"$TEST_ROOT/codex" -c 'read -r -t 600 <> <(:)' &
codex=$!
for _ in {1..50}; do
	if pgrep -x codex >/dev/null; then break; fi
	sleep 0.1
done
codex-git-placeholder-test-subject
[[ -d $TEST_ROOT/leftover/.git ]] || fail 'an empty .git was removed while Codex runs'
printf 'PASS nothing is removed while Codex runs\n'
kill "$codex"
wait "$codex" 2>/dev/null || true
codex=

codex-git-placeholder-test-subject

[[ ! -e $TEST_ROOT/leftover/.git ]] || fail 'an empty .git from a killed run is left'
printf 'PASS an empty .git from a killed run is removed\n'
[[ -d $TEST_ROOT/new/.git ]] || fail 'a .git from a run that just started was removed'
printf 'PASS a new empty .git stays\n'
[[ -f $TEST_ROOT/repository/.git/HEAD ]] || fail 'a repository was removed'
printf 'PASS a repository stays\n'
[[ -L $TEST_ROOT/linked/.git && -d $TEST_ROOT/target/.git ]] || fail 'a symlink was followed or removed'
printf 'PASS a symlink stays and is not followed\n'
if [[ -n $sandbox ]]; then
	[[ -d $TEST_ROOT/mounted/.git ]] || fail 'the .git of a running sandbox was removed'
	printf 'PASS the .git of a running sandbox stays\n'
else
	printf 'SKIP the .git of a running sandbox: no user namespaces here\n'
fi
