#!/usr/bin/env bash
set -euo pipefail

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
export NIX_REMOTE="local?root=$fixture/store"
profile=$fixture/system
now=1700000000
booted=$fixture/booted
export boot_log=$fixture/boot-log
export profile
args=(--profile "$profile" --booted "$booted" --now "$now")

# Each generation has a distinct closure. Only the selected one can refresh
# the fixture boot menu, and it records the profile links it actually sees.
ages=(4000000 300000 300000 259199 200000 172800 86400 -60 1 86399 400000 400000 400000)
for i in "${!ages[@]}"; do
	n=$((i + 1))
	mkdir -p "$fixture/os-$n/bin"
	ln -s "os-$n" "$profile-$n-link"
	touch -h -d "@$((now - ages[i]))" "$profile-$n-link"
done
ln -s system-3-link "$profile"
ln -s os-1 "$booted"
printf '#!%s\n' "$(command -v bash)" >"$profile/bin/switch-to-configuration"
cat >>"$profile/bin/switch-to-configuration" <<'BOOT'
set -eu
[[ $1 == boot ]]
echo boot >>"$boot_log"
[[ -z ${fail_boot:-} ]] || exit 42
nix-env -p "$profile" --list-generations >"$boot_log.menu"
BOOT
chmod +x "$profile/bin/switch-to-configuration"

before=$(nix-env -p "$profile" --list-generations)
if nh-thin-generations "${args[@]}" --booted "$fixture/missing"; then
	fail "accepted an unresolvable booted system"
fi
if nh-thin-generations "${args[@]}" --windows invalid; then
	fail "accepted a nonnumeric window count"
fi
for option in --profile --booted --windows --floor --now; do
	if message=$(nh-thin-generations "${args[@]}" "$option" 2>&1); then
		fail "accepted $option without a value"
	fi
	[[ $message == "nh-thin-generations: $option needs a value" ]] || fail "unclear message for $option: $message"
done
preview=$(nh-thin-generations "${args[@]}" --dry-run)
kept=()
deleted=()
while read -r action n _; do
	case $action in
	keep) kept+=("$n") ;;
	delete) deleted+=("$n") ;;
	esac
done <<<"$preview"
[[ ${kept[*]} == "1 3 4 6 7 8 10 11 12 13" ]] || fail "preview kept ${kept[*]}"
[[ ${deleted[*]} == "2 5 9" ]] || fail "preview deleted ${deleted[*]}"
[[ $(nix-env -p "$profile" --list-generations) == "$before" && ! -e $boot_log ]] || fail "preview changed state"

if fail_boot=1 nh-thin-generations "${args[@]}"; then
	fail "boot update failure was ignored"
else
	[[ $? == 42 ]] || fail "expected boot update to fail after deletion"
fi
for n in "${kept[@]}"; do
	[[ $(realpath -e "$profile-$n-link") == "$fixture/os-$n" ]] || fail "lost generation $n"
done
for n in "${deleted[@]}"; do
	[[ ! -L $profile-$n-link ]] || fail "kept unwanted generation $n"
done
[[ $(readlink "$profile") == system-3-link ]] || fail "changed selected generation"
nh-thin-generations "${args[@]}"
[[ $(cat "$boot_log") == $'boot\nboot' ]] || fail "did not retry boot update"
[[ $(cat "$boot_log.menu") == "$(nix-env -p "$profile" --list-generations)" ]] || fail "stale fixture menu"

# A quiet period leaves only the three newest and the two protected closures.
nh-thin-generations "${args[@]}" --now "$((now + 400000))" --no-boot-update
remaining=()
while read -r n _; do
	remaining+=("$n")
done <<<"$(nix-env -p "$profile" --list-generations)"
[[ ${remaining[*]} == "1 3 11 12 13" ]] || fail "quiet period kept ${remaining[*]}"
[[ $(cat "$boot_log") == $'boot\nboot' ]] || fail "unexpected boot update"

nix-env -p "$profile" --switch-generation 1
[[ $profile -ef $booted ]] || fail "cannot roll back to the booted system"

ln -s os-1 "$profile-14-link"
nh-thin-generations "${args[@]}" --floor 0 --windows 0 --no-boot-update
[[ $profile -ef $booted && $profile-14-link -ef $booted ]] || fail "lost selected or booted generation"
shopt -s nullglob
links=("$profile"-*-link)
((${#links[@]} == 2)) || fail "empty windows and zero floor kept ${#links[@]} generations"

# Generations 1 and 14 share the booted specialisation. Keep the newest
# parent even after selecting a system without that specialisation.
mkdir -p "$fixture/os-1/specialisation" "$fixture/graphics" "$fixture/os-15"
ln -s "$fixture/graphics" "$fixture/os-1/specialisation/graphics"
ln -s os-15 "$profile-15-link"
nix-env -p "$profile" --switch-generation 15
nh-thin-generations "${args[@]}" --booted "$fixture/graphics" --floor 0 --windows 0 --no-boot-update
[[ $profile-14-link/specialisation/graphics -ef $fixture/graphics ]] || fail "lost booted specialisation"
[[ ! -L $profile-1-link && $profile -ef $fixture/os-15 ]] || fail "unexpected specialisation keep set"

# A broken newest generation must never displace a working rollback point.
ln -s missing "$profile-16-link"
if nh-thin-generations "${args[@]}" --booted "$fixture/os-15" --floor 2 --windows 0 --no-boot-update; then
	fail "accepted a broken generation"
fi
[[ -d $profile-14-link && -d $profile-15-link && -L $profile-16-link ]] || fail "invalid profile changed"
