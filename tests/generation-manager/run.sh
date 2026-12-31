#!/usr/bin/env bash
set -euo pipefail
export DRY_RUN=true LC_ALL=C
sut=${GENERATION_MANAGER:-generation-manager}

# The same script with a profile that the test can write: 3, 5 and 8 are older
# than the current generation 9, 10 is newer.
test_root=$(mktemp -d)
trap 'rm -r "$test_root"' EXIT
profile=$test_root/system
for number in 3 5 8 9 10; do
	mkdir "$test_root/$number"
	ln -s "$test_root/$number" "$profile-$number-link"
done
touch -h -d '2020-02-03 04:05:06' "$profile-9-link"
ln -s system-9-link "$profile"
script=$test_root/generation-manager
sed "s|^PROFILE=.*|PROFILE=$profile|" "$(command -v "$sut")" >"$script"
grep -Fxq "PROFILE=$profile" "$script"
chmod +x "$script"
sut=$script

for count in --help two 1.5 -1 0 '' 4 999999999999999999999999; do
	rc=0
	output=$("$sut" rollback "$count" 2>&1) || rc=$?
	if [[ $rc == 0 || $output == *'Would execute:'* ]]; then
		steps=$(grep -c 'Would execute:' <<<"$output" || true)
		printf 'rollback %s: exit %s, %s rollback commands planned\n' "$count" "$rc" "$steps" >&2
		exit 1
	fi
done

planned() {
	"$sut" "$@" | sed -n 's/.*Would execute: //p'
}
steps() {
	local unit='--collect --no-ask-password --quiet --wait --verbose --output=cat --service-type=exec --unit=nixos-rebuild-switch-to-configuration'
	printf '%s\n' "sudo nix-env --switch-generation $1 -p $profile" \
		"sudo systemd-run $unit $profile/bin/switch-to-configuration switch"
}
[[ $(planned rollback) == "$(steps 8)" ]]
[[ $(planned rollback 1) == "$(steps 8)" ]]
[[ $(planned rollback 2) == "$(steps 5)" ]]
[[ $(planned rollback 03) == "$(steps 3)" ]]
printf 'generation-manager: rollback counts passed\n'

for value in 1 yes TRUE; do
	if DRY_RUN=$value "$sut" current >/dev/null 2>&1; then
		printf 'DRY_RUN=%s was accepted\n' "$value" >&2
		exit 1
	fi
done
"$sut" current | grep -Fq 'Date: 2020-02-03 04:05:06'
[[ -z $("$sut" diff 9 999 2>/dev/null || true) ]]
errors=$("$sut" diff 9 999 2>&1) && exit 1
[[ $errors == *'Generation 999 does not exist'* ]]
printf 'generation-manager: dry run values, date and errors passed\n'
