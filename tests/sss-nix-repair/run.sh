#!/usr/bin/env bash
set -euo pipefail

# Damages a store in a private root and lets sss-nix-repair repair it from a
# local binary cache with the real Nix.
test_root=$(mktemp -d)
trap 'chmod -R u+w "$test_root"; rm -r "$test_root"' EXIT
mkdir -p "$test_root/bin" "$test_root/home" "$test_root/paths"
# TRUST_STATUS stands in for the signature check's own exit code. ROOT_REMOTE is
# the store that only root reaches.
cat >"$test_root/bin/sudo" <<EOF
#!$(command -v bash)
if [[ -n \${TRUST_STATUS-} && "\$*" == "nix store verify "* ]]; then exit "\$TRUST_STATUS"; fi
if [[ -n \${ROOT_REMOTE-} ]]; then export NIX_REMOTE="\$ROOT_REMOTE"; fi
exec "\$@"
EOF
chmod +x "$test_root/bin/sudo"

export PATH="$test_root/bin:$PATH" HOME="$test_root/home" TMPDIR="$test_root"
export NIX_REMOTE="local?root=$test_root/root"
export NIX_CONF_DIR="$test_root" NIX_CONFIG="substituters = file://$test_root/cache
require-sigs = false
build-users-group =
experimental-features = nix-command"

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	cat "$test_root/output" >&2 || true
	exit 1
}

add() {
	printf '%s\n' "$1" >"$test_root/paths/$1"
	nix-store --add "$test_root/paths/$1"
}

damage() {
	chmod u+w "$test_root/root$1"
	echo damaged >"$test_root/root$1"
}

repair() {
	local expected=$1 status=0
	shift
	sss-nix-repair --no-clean "$@" >"$test_root/output" 2>&1 </dev/null || status=$?
	[[ $status == "$expected" ]] || fail "expected status $expected, got $status: $*"
}

cached=$(add cached)
missing=$(add missing)
local_only=$(add local-only)
# Nix restores a missing path only while another one refers to it.
nix-instantiate -E "derivation { name = \"referrer\"; system = \"none\"; builder = \"none\"; src = $test_root/paths/missing; }" >/dev/null 2>&1
nix copy --to "file://$test_root/cache" "$cached" "$missing"

damage "$cached"
repair 0 --dry-run
[[ $(<"$test_root/root$cached") == damaged ]] || fail '--dry-run changed the store'
printf 'PASS a dry run leaves the store alone\n'

rm -f "$test_root/root$missing"
repair 0
[[ $(<"$test_root/root$cached") == cached ]] || fail 'the damaged path was not repaired'
[[ $(<"$test_root/root$missing") == missing ]] || fail 'the missing path was not restored'
printf 'PASS damaged and missing paths are repaired\n'

TRUST_STATUS=2 repair 2 --trust
grep -Fq 'some store paths have no trusted signature' "$test_root/output" || fail 'an untrusted path was not reported'
# 130 has the same bit set as 2, but means that the check was interrupted.
TRUST_STATUS=130 repair 130 --trust
grep -Fq 'signature check failed with exit code 130' "$test_root/output" || fail 'an interrupted check was not reported'
printf 'PASS untrusted paths and an interrupted signature check are told apart\n'

# A root of another profile, and a healthy generation with the same number.
profile=$HOME/.local/state/nix/profiles/profile
mkdir -p "${profile%/*}" "$HOME/other" "$test_root/root/nix/var/nix/gcroots/auto"
ln -s "$local_only" "$HOME/other/profile-3-link"
ln -s "$HOME/other/profile-3-link" "$test_root/root/nix/var/nix/gcroots/auto/other"
ln -s "$cached" "$profile-3-link"
ln -s "$cached" "$profile-4-link"
ln -s profile-4-link "$profile"
damage "$cached"
damage "$local_only"
repair 1
if grep -Fq "No roots found for $local_only" "$test_root/output"; then fail 'the fixture root is not registered'; fi
if grep -Fq 'Corrupted user generations' "$test_root/output"; then fail 'a generation of another profile was matched'; fi
[[ $(<"$test_root/root$cached") == cached ]] || fail 'an unrepairable path stopped the other repair'
grep -Fxq "  $local_only" "$test_root/output" || fail 'the unrepairable path was not listed'
if grep -Fxq "  $cached" "$test_root/output"; then fail 'the repaired path was listed as unrepaired'; fi
printf 'PASS only unrepairable paths are listed\n'

# A path with a valid derivation is rebuilt; this one cannot build here.
echo local-only >"$test_root/root$local_only"
drv=$(nix-instantiate -E 'derivation { name = "unbuildable"; system = "none"; builder = "none"; }' 2>/dev/null)
unbuildable=$(nix-store -q --outputs "$drv")
echo built >"$test_root/root$unbuildable"
nix-store --dump "$test_root/root$unbuildable" >"$test_root/nar"
printf '%s\n' "$unbuildable" "$(sha256sum "$test_root/nar" | cut -d ' ' -f 1)" "$(stat -c %s "$test_root/nar")" "$drv" 0 |
	nix-store --load-db
nix-store --verify-path "$unbuildable" || fail 'the fixture path is not valid'
damage "$unbuildable"
repair 1
grep -Fxq "  $unbuildable" "$test_root/output" || fail 'a path whose rebuild failed was not listed'
printf 'PASS a failed rebuild is listed\n'

# Nix forgets a missing path without referrers; its generation is still broken.
echo local-only >"$test_root/root$local_only"
nix-store --delete "$unbuildable" >/dev/null 2>&1
rm -f "$profile-3-link"
ln -s "$local_only" "$profile-3-link"
rm -f "$test_root/root$local_only"
for run in first second; do
	repair 1
	grep -Fxq "  $local_only" "$test_root/output" || fail "the $run run did not list the missing generation"
	grep -Fxq ':: Corrupted user generations: 3' "$test_root/output" || fail "the $run run did not find generation 3"
done
printf 'PASS a generation whose own path is missing is listed on every run\n'

ROOT_REMOTE=$NIX_REMOTE NIX_REMOTE="unix://$test_root/no-daemon" repair 1 --yes
grep -Fq 'the Nix store cannot be reached without sudo' "$test_root/output" || fail 'an unreachable daemon was not reported'
if grep -Fq 'Corrupted user generations' "$test_root/output"; then fail 'an unreachable daemon marked generations as corrupted'; fi
[[ -L $profile-3-link ]] || fail 'a generation was deleted without a reachable daemon'
printf 'PASS no generation counts as corrupted while the daemon is unreachable\n'

# Stands in for a connection that breaks once, and for a daemon that is back
# before the checks end. Generation 3 is damaged, generation 4 is healthy.
for lost in no yes; do
	cat >"$test_root/bin/nix-store" <<EOF
#!$(command -v bash)
if [[ "\$*" == "--verify-path $cached" && ! -e "$test_root/broke" ]]; then
	touch "$test_root/broke"
	exit 1
fi
exec $(PATH=${PATH#*:} command -v nix-store) "\$@"
EOF
	cat >"$test_root/bin/nix" <<EOF
#!$(command -v bash)
if [[ "\$*" == "store info" && $lost == yes && -e "$test_root/broke" && ! -e "$test_root/back" ]]; then
	touch "$test_root/back"
	exit 1
fi
exec $(PATH=${PATH#*:} command -v nix) "\$@"
EOF
	chmod +x "$test_root/bin/nix-store" "$test_root/bin/nix"
	rm -f "$test_root/broke"
	hash -r
	repair 1
	[[ -e $test_root/broke ]] || fail 'the check of the healthy generation did not break'
	if grep -Fxq "  $cached" "$test_root/output"; then fail 'a broken connection marked a healthy path as damaged'; fi
	if [[ $lost == yes ]]; then
		grep -Fq 'the Nix store cannot be reached without sudo' "$test_root/output" || fail 'a daemon that came back was not reported'
		if grep -Fq 'Corrupted user generations' "$test_root/output"; then fail 'a generation was marked during an outage'; fi
	else
		grep -Fxq ':: Corrupted user generations: 3' "$test_root/output" || fail 'the damaged generation was not listed'
	fi
done
printf 'PASS a connection that breaks for a moment marks no healthy generation\n'
