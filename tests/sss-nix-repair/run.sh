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
if [[ "\$1" == -v ]]; then
	echo >>"$test_root/prompts"
	[[ \$(wc -l <"$test_root/prompts") -lt "\${FAILED_PROMPT-99}" ]]
	exit
fi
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
	: >"$test_root/prompts"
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
grep -Fq "    root: $HOME/other/profile-3-link -> " "$test_root/output" || fail 'the root of another profile was not named'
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

# Nix keeps a missing path that another one refers to, and names the file instead.
echo local-only >"$test_root/root$local_only"
kept=$(add kept)
nix-instantiate -E "derivation { name = \"keeper\"; system = \"none\"; builder = \"none\"; src = $test_root/paths/kept; }" >/dev/null 2>&1
rm -f "$profile-3-link" "$test_root/root$kept"
ln -s "$kept" "$profile-3-link"
repair 1
grep -Fxq ':: Corrupted user generations: 3' "$test_root/output" || fail 'a missing path with a referrer was not listed'
if grep -Fq 'could not be checked' "$test_root/output"; then fail 'a missing path with a referrer counted as unchecked'; fi
echo kept >"$test_root/root$kept"
rm -f "$profile-3-link" "$test_root/root$local_only"
ln -s "$local_only" "$profile-3-link"
printf 'PASS a missing path that another one refers to is listed\n'

root_remote=$NIX_REMOTE
ROOT_REMOTE=$root_remote NIX_REMOTE="unix://$test_root/no-daemon" repair 1 --yes
grep -Fq 'some store paths could not be checked' "$test_root/output" || fail 'an unreachable daemon was not reported'
if grep -Fq 'Corrupted user generations' "$test_root/output"; then fail 'an unreachable daemon marked generations as corrupted'; fi
[[ -L $profile-3-link ]] || fail 'a generation was deleted without a reachable daemon'
printf 'PASS no generation counts as corrupted while the daemon is unreachable\n'

# Stands in for connections that break during the checks of a healthy generation,
# while the store answers in between. Generation 3 is damaged, 4 is healthy.
for breaks in 1 2; do
	cat >"$test_root/bin/nix-store" <<EOF
#!$(command -v bash)
if [[ "\$*" == "--verify-path $cached" && \$(wc -l <"$test_root/broken") -lt $breaks ]]; then
	echo >>"$test_root/broken"
	echo 'error: unexpected end-of-file' >&2
	exit 1
fi
exec $(PATH=${PATH#*:} command -v nix-store) "\$@"
EOF
	chmod +x "$test_root/bin/nix-store"
	: >"$test_root/broken"
	hash -r
	repair 1
	[[ $(wc -l <"$test_root/broken") == "$breaks" ]] || fail 'the checks of the healthy generation did not break'
	if grep -Fxq "  $cached" "$test_root/output"; then fail 'a broken connection marked a healthy path as damaged'; fi
	grep -Fxq ':: Corrupted user generations: 3' "$test_root/output" || fail 'the damaged generation was not listed alone'
	if [[ $breaks == 2 ]]; then
		grep -Fxq "$cached: error: unexpected end-of-file" "$test_root/output" || fail 'the unchecked path was not reported'
	elif grep -Fq 'could not be checked' "$test_root/output"; then
		fail 'a path that the second attempt checked was reported as unchecked'
	fi
done
printf 'PASS broken connections mark no healthy generation\n'

# Stands in for a disk that cannot read a generation, and for a daemon that goes
# away before the roots are asked for. No generation holds the loose path.
loose=$(PATH=${PATH#*:} add loose)
damage "$loose"
cat >"$test_root/bin/nix-store" <<EOF
#!$(command -v bash)
case "\$*" in
"--verify-path $cached")
	echo "error: \$READ_ERROR" >&2
	exit 1
	;;
"-q --roots "*)
	echo 'error: cannot connect to socket' >&2
	exit 1
	;;
esac
exec $(PATH=${PATH#*:} command -v nix-store) "\$@"
EOF
for read_error in "opening file \"$cached\": Input/output error" \
	'pread of 6 bytes at offset 0: Input/output error' \
	"reading directory '$cached': Input/output error" \
	"getting status of \"$cached\": Structure needs cleaning" \
	"reading directory '$cached': Bad message"; do
	READ_ERROR=$read_error repair 1
	grep -Fq 'Skipping current user generation 4' "$test_root/output" || fail "an unreadable generation was not listed: $read_error"
done
grep -Fxq "  $loose" "$test_root/output" || fail 'the damaged path without roots was not listed'
grep -Fq "Could not ask Nix for the roots of $cached" "$test_root/output" || fail 'the failed roots query was not reported'
if grep -Fq 'No roots found' "$test_root/output"; then fail 'a failed roots query counted as no roots'; fi
printf 'PASS an unreadable generation and a failed roots query are reported\n'

# Stands in for a disk error on one file of a package that generation 3 uses. Nix
# stops at it without a path. The derivation refers to the package.
part=$(PATH=${PATH#*:} add part)
user=$(PATH=${PATH#*:} nix-instantiate -E "derivation { name = \"user\"; system = \"none\"; builder = \"none\"; src = $test_root/paths/part; }" 2>/dev/null)
rm -f "$profile-3-link"
ln -s "$user" "$profile-3-link"
ln -s "$profile-3-link" "$test_root/root/nix/var/nix/gcroots/auto/generation"
cat >"$test_root/bin/nix-store" <<EOF
#!$(command -v bash)
if [[ "\$*" == "--verify --check-contents --repair "* || "\$*" == "--verify-path $part" ]]; then
	echo 'error: pread of 6 bytes at offset 0: Input/output error' >&2
	exit 1
fi
exec $(PATH=${PATH#*:} command -v nix-store) "\$@"
EOF
damage "$cached"
FAILED_PROMPT=1 repair 1 --yes
grep -Fq 'sudo failed, so the store was not verified' "$test_root/output" || fail 'the failed first sudo was not reported'
if grep -Fq 'could not be repaired' "$test_root/output"; then fail 'damage was listed without a repair'; fi
[[ -L $profile-3-link ]] || fail 'a generation was deleted without a repair'
FAILED_PROMPT=2 repair 1
if grep -Fxq "  $cached" "$test_root/output"; then fail 'a path that sudo could not repair counted as damaged'; fi
grep -Fq "$cached: not repaired, because sudo failed" "$test_root/output" || fail 'the failed sudo was not reported'
if grep -Fq "/system-*-link: " "$test_root/output"; then fail 'a profile without generations was reported'; fi
repair 1
[[ $(<"$test_root/root$cached") == cached ]] || fail 'a damaged path was not repaired after a disk error'
if grep -Fxq "  $cached" "$test_root/output"; then fail 'a repaired path was listed after a disk error'; fi
grep -Fxq "  $part" "$test_root/output" || fail 'the unreadable package was not listed'
grep -Fxq ':: Corrupted user generations: 3' "$test_root/output" || fail 'the generation of the unreadable package was not listed'
printf 'PASS after a disk error, only what cannot be repaired is listed\n'

rm -f "$test_root/bin/nix-store"
hash -r
echo loose >"$test_root/root$loose"
damage "$cached"
rm -r "$test_root/cache"

# The same script with a system profile that the test can write.
system=$test_root/system
script=$test_root/bin/sss-nix-repair
sed "s|^SYSTEM_PROFILE=.*|SYSTEM_PROFILE=$system|" "$(command -v sss-nix-repair)" >"$script"
grep -Fxq "SYSTEM_PROFILE=$system" "$script" || fail 'the system profile was not replaced'
chmod +x "$script"
cat >"$test_root/bin/sudo" <<EOF
#!$(command -v bash)
if [[ "\$1" == -v ]]; then exit 0; fi
echo "\$*" >>"$test_root/sudo.log"
if [[ "\$*" == "$system/bin/switch-to-configuration boot" ]]; then
	[[ -z \${BOOT_FILE-} || \$(<"\$BOOT_FILE") == boot ]] || exit 1
	exit "\${BOOT_STATUS-0}"
fi
exec "\$@"
EOF
hash -r
for boot_status in 1 0; do
	rm -f "$system" "$system"-*-link
	ln -s "$cached" "$system-1-link"
	ln -s "$kept" "$system-2-link"
	ln -s system-2-link "$system"
	: >"$test_root/sudo.log"
	BOOT_STATUS=$boot_status repair 1 --yes
	[[ ! -L $system-1-link ]] || fail 'the damaged system generation was not deleted'
	grep -E 'switch-to-configuration|store gc|delete-generations' "$test_root/sudo.log" >"$test_root/steps"
	{
		echo "nix-env -p $system --delete-generations 1"
		echo "$system/bin/switch-to-configuration boot"
		if [[ $boot_status == 0 ]]; then echo 'nix store gc'; fi
	} | diff - "$test_root/steps" || fail 'wrong steps after a deleted system generation'
done
printf 'PASS the boot menu is refreshed before the garbage collection\n'

# The boot menu needs a file of a damaged path. The package brings its own nh.
boot=$(add boot)
nix copy --to "file://$test_root/cache" "$boot"
rm -f "$profile" "$profile"-*-link "$system-2-link"
ln -s "$boot" "$system-3-link"
ln -sfn system-3-link "$system"
ln -s "$system-3-link" "$test_root/root/nix/var/nix/gcroots/auto/system"
printf '#!%s\necho "nh $*" >>"%s"\n' "$(command -v bash)" "$test_root/sudo.log" >"$test_root/bin/nh"
chmod +x "$test_root/bin/nh"
sed -i "s|run_cmd nh |run_cmd $test_root/bin/nh |" "$script"
for state in damaged healthy; do
	if [[ $state == damaged ]]; then damage "$boot"; fi
	: >"$test_root/sudo.log"
	BOOT_FILE=$test_root/root$boot "$script" --yes >"$test_root/output" 2>&1 </dev/null || fail "a run with $state boot files failed"
	{
		echo 'nh clean all --no-gc --keep-since 14d --keep 3'
		echo "$system/bin/switch-to-configuration boot"
		if [[ $state == healthy ]]; then echo 'nix store gc'; fi
		echo 'nix-store --verify --check-contents --repair --option min-free 0'
		if [[ $state == damaged ]]; then
			echo "$system/bin/switch-to-configuration boot"
			echo 'nix store gc'
		fi
	} | diff - <(grep -v list-generations "$test_root/sudo.log") || fail "wrong steps with $state boot files"
done
printf 'PASS after nh clean, the garbage collection waits for a boot menu refresh\n'

damage "$boot"
: >"$test_root/sudo.log"
"$script" --yes --no-clean >"$test_root/output" 2>&1 </dev/null || fail 'the repair without nh clean failed'
printf '%s\n' 'nix-store --verify --check-contents --repair --option min-free 0' "$system/bin/switch-to-configuration boot" |
	diff - <(grep -v list-generations "$test_root/sudo.log") || fail 'wrong steps without nh clean'
printf 'PASS a repair without nh clean refreshes the boot menu\n'
