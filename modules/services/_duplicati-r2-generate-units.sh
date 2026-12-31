# shellcheck shell=bash
# duplicati-r2.nix sets unit_after and unit_requires_line.
# shellcheck disable=SC2154
set -euo pipefail

config_source="${DUPLICATI_R2_CONFIG_SOURCE:?}"
config_dest="${DUPLICATI_R2_CONFIG_DEST:?}"
backup_exec="${DUPLICATI_R2_BACKUP_EXEC:?}"
verify_exec="${DUPLICATI_R2_VERIFY_EXEC:?}"
default_bucket="${DUPLICATI_R2_DEFAULT_BUCKET:-duplicati-nixos-backups}"
default_state_dir="${DUPLICATI_R2_DEFAULT_STATE_DIR:-/var/lib/duplicati-r2}"
default_env_file="${DUPLICATI_R2_DEFAULT_ENV_FILE:-/etc/duplicati/r2.env}"
verify_samples_default="${DUPLICATI_R2_VERIFY_SAMPLES_DEFAULT:-200}"

unit_dir=/run/systemd/system
mkdir -p "$unit_dir"
mkdir -p "$(dirname "$config_dest")"
install -d -m 0700 "$(dirname "$config_dest")/locks"

if [ "$config_source" != "$config_dest" ]; then
	if [ -s "$config_source" ]; then
		install -D -m 0400 "$config_source" "$config_dest"
	else
		rm -f "$config_dest"
	fi
fi

# The timers go first and without a reload of systemd. A reload that finds the
# service file of a running backup missing kills it after 90 seconds.
remove_timers() {
	local unit base
	shopt -s nullglob
	for unit in "$unit_dir"/duplicati-r2-{backup,verify}-*.timer; do
		base="$(basename "$unit")"
		systemctl stop "$base" 2>/dev/null || true
		systemctl disable --runtime --no-reload "$base" 2>/dev/null || true
		rm -f "$unit"
	done
	shopt -u nullglob
}

# Removes the services that this run did not write. A backup or verification that
# is running keeps its file, so it can finish, and a later run removes the file.
remove_old_services() {
	local unit base text
	shopt -s nullglob
	for unit in "$unit_dir"/duplicati-r2-{backup,verify}-*.service; do
		base="$(basename "$unit")"
		if [ -n "${written_services[$base]+x}" ]; then
			continue
		fi
		if [ "$(systemctl show --property=MainPID --value "$base")" = 0 ]; then
			# It can be waiting for a retry.
			systemctl stop "$base" 2>/dev/null || true
			rm -f "$unit"
		else
			text="$(<"$unit")"
			printf '%s\n' "${text/$'\n'Restart=on-failure/}" >"$unit"
			echo "duplicati-r2 generator: $base has no target now, but is running and can finish" >&2
		fi
	done
	shopt -u nullglob
}

fail_generation() {
	remove_timers
	written_services=()
	remove_old_services
	systemctl daemon-reload
	echo "$1" >&2
	exit 1
}

# Append a sentinel so command substitution preserves trailing newlines.
jq_raw_field() {
	local expr="$1"
	shift
	jq -j "($expr) // \"\" | tostring | . + \"x\"" "$@"
}

reject_newlines() {
	local field="$1"
	local value="$2"
	if [[ "$value" == *$'\n'* || "$value" == *$'\r'* ]]; then
		fail_generation "duplicati-r2 generator: $field contains a newline"
	fi
}

# A trailing backslash in OnCalendar= makes systemd join the next line.
reject_trailing_backslash() {
	local field="$1"
	local value="$2"
	if [[ "$value" == *\\ ]]; then
		fail_generation "duplicati-r2 generator: $field ends with a backslash"
	fi
}

escape_systemd_specifiers() {
	printf '%s' "${1//%/%%}"
}

systemd_env_line() {
	local key="$1"
	local value="$2"
	value="${value//\\/\\\\}"
	value="${value//\"/\\\"}"
	value="${value//%/%%}"
	printf 'Environment="%s=%s"\n' "$key" "$value"
}

declare -A seen_slugs=()
declare -A written_services=()
remove_timers

if [ ! -s "$config_dest" ]; then
	remove_old_services
	systemctl daemon-reload
	echo "duplicati-r2 generator: enabled but manifest $config_dest is missing or empty" >&2
	exit 1
fi

mapfile -t entries < <(jq -r '.targets // {} | to_entries[] | @base64' "$config_dest")

bucket=$(jq_raw_field '.bucket' "$config_dest")
bucket="${bucket%x}"
if [ -z "$bucket" ] || [ "$bucket" = "null" ]; then
	bucket="$default_bucket"
fi

state_dir=$(jq_raw_field '.stateDir' "$config_dest")
state_dir="${state_dir%x}"
if [ -z "$state_dir" ] || [ "$state_dir" = "null" ]; then
	state_dir="$default_state_dir"
fi

env_file=$(jq_raw_field '.environmentFile' "$config_dest")
env_file="${env_file%x}"
if [ -z "$env_file" ] || [ "$env_file" = "null" ]; then
	env_file="$default_env_file"
fi

manifest_hostname=$(jq_raw_field '.hostname' "$config_dest")
manifest_hostname="${manifest_hostname%x}"
if [ -z "$manifest_hostname" ] || [ "$manifest_hostname" = "null" ]; then
	manifest_hostname=""
fi

verify_oncalendar=$(jq_raw_field '.verify.onCalendar' "$config_dest")
verify_oncalendar="${verify_oncalendar%x}"
verify_samples=$(jq_raw_field '.verify.samples' "$config_dest")
verify_samples="${verify_samples%x}"
if [ -z "$verify_samples" ] || [ "$verify_samples" = "null" ]; then
	verify_samples="$verify_samples_default"
fi

reject_newlines "config path" "$config_dest"
reject_newlines "bucket" "$bucket"
reject_newlines "stateDir" "$state_dir"
reject_newlines "environmentFile" "$env_file"
reject_newlines "hostname" "$manifest_hostname"
reject_newlines "verify.onCalendar" "$verify_oncalendar"
reject_newlines "verify.samples" "$verify_samples"
reject_trailing_backslash "verify.onCalendar" "$verify_oncalendar"

mkdir -p "$state_dir"

backup_timers=()
verify_timers=()

for encoded in "${entries[@]}"; do
	entry=$(echo "$encoded" | base64 --decode)
	slug=$(jq_raw_field '.key' <<<"$entry")
	slug="${slug%x}"
	enable=$(echo "$entry" | jq -r '.value.enable')
	if [ "$enable" = "false" ]; then
		echo "duplicati-r2 generator: target $slug disabled, skipping" >&2
		continue
	fi
	reject_newlines "target key" "$slug"
	schedule=$(jq_raw_field '.value.onCalendar // .value.schedule' <<<"$entry")
	schedule="${schedule%x}"
	reject_newlines "target $slug onCalendar" "$schedule"
	reject_trailing_backslash "target $slug onCalendar" "$schedule"
	[ -n "$schedule" ] || {
		echo "duplicati-r2 generator: target $slug missing onCalendar" >&2
		continue
	}

	# Match _duplicati-r2-target-setup.sh/repair/restore/duplicati-r2-tools character-wise gsub so
	# multibyte characters collapse identically and db_slug collisions cannot
	# slip past the unit-slug collision check.
	slug_safe=$(jq -nr --arg s "$slug" '$s | gsub("[^A-Za-z0-9_\\-]"; "-")')
	while [ "${slug_safe#-}" != "$slug_safe" ]; do slug_safe="${slug_safe#-}"; done
	while [ "${slug_safe%-}" != "$slug_safe" ]; do slug_safe="${slug_safe%-}"; done
	if [ -z "$slug_safe" ]; then
		slug_safe="target"
	fi
	if [ -n "${seen_slugs[$slug_safe]+x}" ]; then
		prev_slug="${seen_slugs[$slug_safe]}"
		fail_generation "duplicati-r2 generator: targets '$prev_slug' and '$slug' collide on unit slug '$slug_safe'"
	fi
	seen_slugs[$slug_safe]="$slug"

	slug_desc=$(escape_systemd_specifiers "$slug")
	service="duplicati-r2-backup-$slug_safe.service"
	timer="duplicati-r2-backup-$slug_safe.timer"

	cat >"$unit_dir/$service" <<EOF
[Unit]
Description=Duplicati R2 backup ($slug_desc)
After=${unit_after}${unit_requires_line}
Wants=network-online.target
StartLimitBurst=3
StartLimitIntervalSec=1h

[Service]
Type=oneshot
Restart=on-failure
RestartSec=10m
$(systemd_env_line DUPLICATI_R2_CONFIG "$config_dest")
$(systemd_env_line DUPLICATI_R2_TARGET "$slug")
$(systemd_env_line DUPLICATI_R2_DEFAULT_BUCKET "$bucket")
$(systemd_env_line DUPLICATI_R2_DEFAULT_STATE_DIR "$state_dir")
$(systemd_env_line DUPLICATI_R2_DEFAULT_ENV_FILE "$env_file")
$(if [ -n "$manifest_hostname" ]; then systemd_env_line DEFAULT_HOSTNAME "$manifest_hostname"; fi)
ExecStart=$backup_exec
EOF

	cat >"$unit_dir/$timer" <<EOF
[Unit]
Description=Schedule Duplicati R2 backup ($slug_desc)

[Timer]
OnCalendar=$schedule
Persistent=true
Unit=$service

[Install]
WantedBy=timers.target
EOF

	backup_timers+=("$timer")
	written_services[$service]=1

	if [ -n "$verify_oncalendar" ]; then
		verify_service="duplicati-r2-verify-$slug_safe.service"
		verify_timer="duplicati-r2-verify-$slug_safe.timer"

		cat >"$unit_dir/$verify_service" <<EOF
[Unit]
Description=Duplicati R2 verification ($slug_desc)
After=${unit_after}${unit_requires_line}
Wants=network-online.target

[Service]
Type=oneshot
$(systemd_env_line DUPLICATI_R2_CONFIG "$config_dest")
$(systemd_env_line DUPLICATI_R2_TARGET "$slug")
$(systemd_env_line DUPLICATI_R2_DEFAULT_BUCKET "$bucket")
$(systemd_env_line DUPLICATI_R2_DEFAULT_STATE_DIR "$state_dir")
$(systemd_env_line DUPLICATI_R2_DEFAULT_ENV_FILE "$env_file")
$(systemd_env_line DUPLICATI_R2_VERIFY_SAMPLES "$verify_samples")
$(if [ -n "$manifest_hostname" ]; then systemd_env_line DEFAULT_HOSTNAME "$manifest_hostname"; fi)
ExecStart=$verify_exec
EOF

		cat >"$unit_dir/$verify_timer" <<EOF
[Unit]
Description=Schedule Duplicati R2 verification ($slug_desc)

[Timer]
OnCalendar=$verify_oncalendar
Persistent=true
Unit=$verify_service

[Install]
WantedBy=timers.target
EOF

		verify_timers+=("$verify_timer")
		written_services[$verify_service]=1
	fi
done

remove_old_services
systemctl daemon-reload

if [ "${#backup_timers[@]}" -eq 0 ]; then
	if jq -e '.targets | type == "object" and length > 0 and all(.[]; .enable == false)' "$config_dest" >/dev/null; then
		echo "duplicati-r2 generator: all targets explicitly disabled, backups paused" >&2
		exit 0
	fi
	echo "duplicati-r2 generator: enabled but generated zero backup timers, check manifest targets" >&2
	exit 1
fi

failed=0
for timer in "${backup_timers[@]}" "${verify_timers[@]}"; do
	if ! systemctl enable --runtime "$timer" >/dev/null; then
		echo "Failed to enable systemd timer $timer" >&2
		failed=1
	elif ! systemctl start "$timer" >/dev/null; then
		echo "Failed to start systemd timer $timer" >&2
		failed=1
	fi
done
exit "$failed"
