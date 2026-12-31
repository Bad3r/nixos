#!/usr/bin/env bash
set -euo pipefail

subject=$(command -v duplicati-r2-generator-test-subject)
test_root=$(mktemp -d)
trap 'rm -r "$test_root"' EXIT
mkdir -p "$test_root/bin"

# Redirect runtime units and systemctl without touching the host's systemd.
# The test directory variable expands when the generated script runs.
# shellcheck disable=SC2016
sed -e '/^export PATH=/d' \
	-e 's|unit_dir=/run/systemd/system|unit_dir="${DUPLICATI_R2_TEST_UNIT_DIR:?}"|' \
	"$subject" >"$test_root/generator.sh"
printf '#!%s\n' "$(command -v bash)" >"$test_root/bin/systemctl"
cat >>"$test_root/bin/systemctl" <<'EOF'
set -euo pipefail
printf '%s\n' "$*" >> "${DUPLICATI_R2_TEST_SYSTEMCTL_LOG:?}"
if [[ $1 == show ]]; then
	if [[ "${*: -1}" == "${DUPLICATI_R2_TEST_RUNNING:-}" ]]; then echo 42; else echo 0; fi
fi
# A reload must find the file of a service that is running.
if [[ $1 == daemon-reload || $1 == disable && $* != *--no-reload* ]] && [[ -n ${DUPLICATI_R2_TEST_RUNNING:-} ]]; then
	[[ -e $DUPLICATI_R2_TEST_UNIT_DIR/$DUPLICATI_R2_TEST_RUNNING ]] || echo missing >>"$DUPLICATI_R2_TEST_SYSTEMCTL_LOG"
fi
[[ $* != "${DUPLICATI_R2_TEST_SYSTEMCTL_FAIL:-}" ]]
EOF
chmod +x "$test_root/bin/systemctl"
export PATH="$test_root/bin:$PATH"

run_case() {
	local name=$1 manifest=$2 expected_status=$3 expected_timers=$4 diagnostic=$5
	local case_dir="$test_root/$name" status=0 timers
	mkdir -p "$case_dir/units"
	: >"$case_dir/units/duplicati-r2-backup-stale.timer"
	: >"$case_dir/units/duplicati-r2-backup-stale.service"
	printf '[Service]\nRestart=on-failure\nRestartSec=10m\n' >"$case_dir/units/duplicati-r2-backup-active.service"
	: >"$case_dir/systemctl.log"
	if [[ $manifest != missing ]]; then
		printf '%s' "$manifest" >"$case_dir/manifest.json"
	fi
	DUPLICATI_R2_CONFIG_SOURCE="$case_dir/manifest.json" \
		DUPLICATI_R2_CONFIG_DEST="$case_dir/manifest.json" \
		DUPLICATI_R2_BACKUP_EXEC=/bin/false \
		DUPLICATI_R2_VERIFY_EXEC=/bin/false \
		DUPLICATI_R2_DEFAULT_STATE_DIR="$case_dir/state" \
		DUPLICATI_R2_TEST_UNIT_DIR="$case_dir/units" \
		DUPLICATI_R2_TEST_SYSTEMCTL_LOG="$case_dir/systemctl.log" \
		bash "$test_root/generator.sh" >"$case_dir/stdout" 2>"$case_dir/stderr" || status=$?
	if [[ $status -ne $expected_status ]]; then
		printf '%s: expected status %s, got %s\n' "$name" "$expected_status" "$status" >&2
		cat "$case_dir/stderr" >&2
		exit 1
	fi
	shopt -s nullglob
	timers=("$case_dir/units/duplicati-r2-backup-"*.timer)
	shopt -u nullglob
	[[ ${#timers[@]} -eq $expected_timers ]]
	[[ ! -e $case_dir/units/duplicati-r2-backup-stale.timer ]]
	[[ ! -e $case_dir/units/duplicati-r2-backup-stale.service ]]
	grep -Fxq 'stop duplicati-r2-backup-stale.timer' "$case_dir/systemctl.log"
	grep -Fxq 'daemon-reload' "$case_dir/systemctl.log"
	if [[ -n $diagnostic ]]; then
		grep -Fq "$diagnostic" "$case_dir/stderr"
	fi
	if [[ $expected_timers -gt 0 ]]; then
		grep -Fxq 'enable --runtime duplicati-r2-backup-active.timer' "$case_dir/systemctl.log"
		grep -Fxq 'start duplicati-r2-backup-active.timer' "$case_dir/systemctl.log"
	elif grep -Eq '^(enable|start) ' "$case_dir/systemctl.log"; then
		printf '%s: unexpectedly enabled or started a timer\n' "$name" >&2
		exit 1
	fi
	printf 'PASS %s\n' "$name"
}

run_case all-disabled '{"targets":{"a":{"enable":false},"b":{"enable":false}}}' 0 0 'all targets explicitly disabled'
run_case empty-targets '{"targets":{}}' 1 0 'generated zero backup timers'
run_case absent-targets '{}' 1 0 'generated zero backup timers'
run_case missing-manifest missing 1 0 'missing or empty'
run_case empty-manifest '' 1 0 'missing or empty'
run_case enabled-without-schedule '{"targets":{"active":{"enable":true}}}' 1 0 'generated zero backup timers'
run_case implicit-without-schedule '{"targets":{"active":{}}}' 1 0 'generated zero backup timers'
run_case mixed-without-schedule '{"targets":{"paused":{"enable":false},"active":{}}}' 1 0 'generated zero backup timers'
run_case enabled '{"targets":{"active":{"enable":true,"onCalendar":"daily"}}}' 0 1 ''
run_case implicit-enabled '{"targets":{"active":{"onCalendar":"daily"}}}' 0 1 ''
run_case mixed '{"targets":{"paused":{"enable":false},"active":{"onCalendar":"daily"}}}' 0 1 ''

# A running backup keeps going, whether its target stays, is disabled, or the manifest is wrong.
export DUPLICATI_R2_TEST_RUNNING=duplicati-r2-backup-active.service
run_case running-kept '{"targets":{"active":{"onCalendar":"daily"}}}' 0 1 ''
grep -q '^ExecStart=' "$test_root/running-kept/units/$DUPLICATI_R2_TEST_RUNNING"
run_case running-disabled '{"targets":{"active":{"enable":false}}}' 0 0 'is running and can finish'
run_case running-newline '{"targets":{"active":{"onCalendar":"a\nb"}}}' 1 0 'contains a newline'
for name in running-disabled running-newline; do
	[[ $(<"$test_root/$name/units/$DUPLICATI_R2_TEST_RUNNING") == $'[Service]\nRestartSec=10m' ]]
done
for name in running-kept running-disabled running-newline; do
	if grep -Fxq -e missing -e "stop $DUPLICATI_R2_TEST_RUNNING" "$test_root/$name/systemctl.log"; then
		printf '%s: the running backup was stopped or lost its file\n' "$name" >&2
		exit 1
	fi
done
unset DUPLICATI_R2_TEST_RUNNING
[[ ! -e $test_root/all-disabled/units/duplicati-r2-backup-active.service ]]
printf 'PASS running backups can finish\n'

# systemd refuses a timer with an invalid date. The others still start.
DUPLICATI_R2_TEST_SYSTEMCTL_FAIL='start duplicati-r2-backup-a-bad.timer' run_case one-bad-timer \
	'{"targets":{"a-bad":{"onCalendar":"nonsense"},"active":{"onCalendar":"daily"}},"verify":{"onCalendar":"weekly"}}' \
	1 2 'Failed to start systemd timer duplicati-r2-backup-a-bad.timer'
for timer in verify-a-bad verify-active; do
	grep -Fxq "start duplicati-r2-$timer.timer" "$test_root/one-bad-timer/systemctl.log"
done
printf 'PASS a refused timer does not keep the others from starting\n'

run_case verified '{"targets":{"active":{"onCalendar":"daily"}},"verify":{"onCalendar":"weekly","samples":50}}' 0 1 ''
for operation in backup verify; do
	grep -Fxq "Environment=\"DUPLICATI_R2_DEFAULT_STATE_DIR=$test_root/verified/state\"" \
		"$test_root/verified/units/duplicati-r2-$operation-active.service"
done
grep -Fxq 'Environment="DUPLICATI_R2_VERIFY_SAMPLES=50"' "$test_root/verified/units/duplicati-r2-verify-active.service"
printf 'PASS verify units share the backup state directory\n'
# A retry would download other random samples and could hide the damage.
if grep -q '^Restart=' "$test_root/verified/units/duplicati-r2-verify-active.service"; then
	printf 'FAIL: the verify unit restarts after a failure\n' >&2
	exit 1
fi
printf 'PASS a failed verify unit stays failed\n'

# Spaces, specifiers, quotes, and backslashes stay intact in unit directives.
special_dir="$test_root/special"
mkdir -p "$special_dir/units"
: >"$special_dir/systemctl.log"
jq -n --arg root "$special_dir" '{
  stateDir: ($root + "/state dir"),
  targets: {"my photos 100%data \"q\" \\b\\": {onCalendar: "daily"}}
}' >"$special_dir/manifest.json"
DUPLICATI_R2_CONFIG_SOURCE="$special_dir/manifest.json" \
	DUPLICATI_R2_CONFIG_DEST="$special_dir/manifest.json" \
	DUPLICATI_R2_BACKUP_EXEC=/bin/false \
	DUPLICATI_R2_VERIFY_EXEC=/bin/false \
	DUPLICATI_R2_DEFAULT_STATE_DIR="$special_dir/state" \
	DUPLICATI_R2_TEST_UNIT_DIR="$special_dir/units" \
	DUPLICATI_R2_TEST_SYSTEMCTL_LOG="$special_dir/systemctl.log" \
	bash "$test_root/generator.sh" >"$special_dir/stdout" 2>"$special_dir/stderr"
special_unit=("$special_dir/units/duplicati-r2-backup-"*.service)
grep -Fxq 'Description=Duplicati R2 backup (my photos 100%%data "q" \b\)' "${special_unit[0]}"
grep -Fxq 'Environment="DUPLICATI_R2_TARGET=my photos 100%%data \"q\" \\b\\"' "${special_unit[0]}"
grep -Fxq "Environment=\"DUPLICATI_R2_DEFAULT_STATE_DIR=$special_dir/state dir\"" "${special_unit[0]}"
printf 'PASS generated units quote and escape special characters\n'

run_case disabled-newline-key '{"targets":{"bad\nkey":{"enable":false}}}' 0 0 'all targets explicitly disabled'

# Interior and trailing newlines fail closed without creating stateDir or partial units.
for newline_case in \
	'target-key|{"targets":{"bad\nkey":{"onCalendar":"daily"}}}|target key contains a newline' \
	'trailing-target-key|{"targets":{"photos\n":{"onCalendar":"daily"}}}|target key contains a newline' \
	'schedule|{"targets":{"active":{"onCalendar":"daily\nExecStart=/bin/sh"}}}|contains a newline' \
	'trailing-schedule|{"targets":{"active":{"onCalendar":"daily\n"}}}|contains a newline'; do
	IFS='|' read -r nl_name nl_manifest nl_diag <<<"$newline_case"
	run_case "newline-$nl_name" "$nl_manifest" 1 0 "$nl_diag"
done

nl_state_manifest=$(jq -nc --arg dir "$test_root/newline-statedir/evil"$'\n'"ExecStart=/bin/sh" \
	'{stateDir: $dir, targets: {active: {onCalendar: "daily"}}}')
run_case newline-statedir "$nl_state_manifest" 1 0 'stateDir contains a newline'
[[ ! -e "$test_root/newline-statedir/evil"$'\n'"ExecStart=/bin/sh" ]]

nl_trailing_state_manifest=$(jq -nc --arg dir "$test_root/newline-trailing-statedir/trailing"$'\n' \
	'{stateDir: $dir, targets: {active: {onCalendar: "daily"}}}')
run_case newline-trailing-statedir "$nl_trailing_state_manifest" 1 0 'stateDir contains a newline'
[[ ! -e "$test_root/newline-trailing-statedir/trailing" ]]
[[ ! -e "$test_root/newline-trailing-statedir/trailing"$'\n' ]]
printf 'PASS newline validation rejects trailing newlines before mkdir\n'

# Trailing backslashes in OnCalendar= would act as systemd line continuations.
for backslash_case in \
	'schedule|{"targets":{"active":{"onCalendar":"daily\\"}}}|onCalendar ends with a backslash' \
	'verify-schedule|{"targets":{"active":{"onCalendar":"daily"}},"verify":{"onCalendar":"weekly\\"}}|verify.onCalendar ends with a backslash'; do
	IFS='|' read -r bs_name bs_manifest bs_diag <<<"$backslash_case"
	run_case "backslash-$bs_name" "$bs_manifest" 1 0 "$bs_diag"
done

# Colliding enabled targets fail closed instead of overwriting each other.
run_case slug-collision \
	'{"targets":{"archive.2026":{"onCalendar":"daily"},"archive-2026":{"onCalendar":"weekly"}}}' \
	1 0 'collide on unit slug'
grep -Fq 'archive.2026' "$test_root/slug-collision/stderr"
grep -Fq 'archive-2026' "$test_root/slug-collision/stderr"

# Disabled targets do not collide with an enabled target on the same slug.
disabled_collision_dir="$test_root/disabled-collision"
mkdir -p "$disabled_collision_dir/units"
: >"$disabled_collision_dir/systemctl.log"
printf '%s' '{"targets":{"active.old":{"enable":false,"onCalendar":"daily"},"active-old":{"onCalendar":"daily"}}}' \
	>"$disabled_collision_dir/manifest.json"
DUPLICATI_R2_CONFIG_SOURCE="$disabled_collision_dir/manifest.json" \
	DUPLICATI_R2_CONFIG_DEST="$disabled_collision_dir/manifest.json" \
	DUPLICATI_R2_BACKUP_EXEC=/bin/false \
	DUPLICATI_R2_VERIFY_EXEC=/bin/false \
	DUPLICATI_R2_DEFAULT_STATE_DIR="$disabled_collision_dir/state" \
	DUPLICATI_R2_TEST_UNIT_DIR="$disabled_collision_dir/units" \
	DUPLICATI_R2_TEST_SYSTEMCTL_LOG="$disabled_collision_dir/systemctl.log" \
	bash "$test_root/generator.sh" >"$disabled_collision_dir/stdout" 2>"$disabled_collision_dir/stderr"
[[ -e $disabled_collision_dir/units/duplicati-r2-backup-active-old.timer ]]
grep -Fxq 'enable --runtime duplicati-r2-backup-active-old.timer' "$disabled_collision_dir/systemctl.log"
printf 'PASS disabled target does not block enabled target on same slug\n'

# Multibyte target keys normalize character-wise to match db_slug and catch collisions.
run_case multibyte-slug-collision \
	'{"targets":{"aéb":{"onCalendar":"daily"},"a-b":{"onCalendar":"weekly"}}}' \
	1 0 'collide on unit slug'
grep -Fq 'aéb' "$test_root/multibyte-slug-collision/stderr"
grep -Fq 'a-b' "$test_root/multibyte-slug-collision/stderr"

multibyte_dir="$test_root/multibyte-single"
mkdir -p "$multibyte_dir/units"
: >"$multibyte_dir/systemctl.log"
printf '%s' '{"targets":{"aéb":{"onCalendar":"daily"}}}' >"$multibyte_dir/manifest.json"
DUPLICATI_R2_CONFIG_SOURCE="$multibyte_dir/manifest.json" \
	DUPLICATI_R2_CONFIG_DEST="$multibyte_dir/manifest.json" \
	DUPLICATI_R2_BACKUP_EXEC=/bin/false \
	DUPLICATI_R2_VERIFY_EXEC=/bin/false \
	DUPLICATI_R2_DEFAULT_STATE_DIR="$multibyte_dir/state" \
	DUPLICATI_R2_TEST_UNIT_DIR="$multibyte_dir/units" \
	DUPLICATI_R2_TEST_SYSTEMCTL_LOG="$multibyte_dir/systemctl.log" \
	bash "$test_root/generator.sh" >"$multibyte_dir/stdout" 2>"$multibyte_dir/stderr"
[[ -e $multibyte_dir/units/duplicati-r2-backup-a-b.timer ]]
[[ ! -e $multibyte_dir/units/duplicati-r2-backup-a--b.timer ]]
printf 'PASS multibyte target normalizes character-wise to match db_slug\n'
