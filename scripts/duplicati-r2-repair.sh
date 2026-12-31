#!/usr/bin/env bash
set -euo pipefail

usage() {
	cat <<'USAGE'
Usage: duplicati-r2-repair.sh [--list-broken-files] [--purge-broken-files] [--rebuild-missing-dblocks] <target> [-- <duplicati-cli args>]

Flags:
  --list-broken-files        Run duplicati-cli list-broken-files instead of repair.
  --purge-broken-files       Run duplicati-cli purge-broken-files (always runs list-broken-files first).
  --rebuild-missing-dblocks  Add --rebuild-missing-dblock-files=true when running repair.

Environment variables:
  DUPLICATI_R2_CONFIG    Override path to the rendered Duplicati config (default: /run/duplicati-r2/config.json)
  DUPLICATI_R2_LOCK_DIR  Override directory of the per-target locks (default: /run/duplicati-r2/locks)

Manifest extraArgs must be an array of strings (missing/null means none).
List/purge omit inherited --include/--exclude options. Explicit CLI arguments
and parameter files are forwarded unchanged and must suit the operation.

Examples:
  sudo ./duplicati-r2-repair.sh bankdata
  sudo ./duplicati-r2-repair.sh --list-broken-files bankdata
  sudo ./duplicati-r2-repair.sh --purge-broken-files bankdata -- --dry-run
  sudo DUPLICATI_R2_CONFIG=/path/to/config ./duplicati-r2-repair.sh bankdata -- --no-auto-compact
USAGE
}

require_cmd() {
	if ! command -v "$1" >/dev/null 2>&1; then
		echo "missing required command: $1" >&2
		exit 127
	fi
}

require_cmd jq
require_cmd duplicati-cli
require_cmd flock
require_cmd install

log_level="${DUPLICATI_R2_LOG_LEVEL:-Warning}"

list_broken=false
purge_broken=false
rebuild_dblocks=false
target=""
passthrough=()

while [[ $# -gt 0 ]]; do
	case "$1" in
	--list-broken-files)
		list_broken=true
		shift
		;;
	--purge-broken-files)
		purge_broken=true
		list_broken=true
		shift
		;;
	--rebuild-missing-dblocks)
		rebuild_dblocks=true
		shift
		;;
	--help | -h)
		usage
		exit 0
		;;
	--)
		shift
		passthrough+=("$@")
		break
		;;
	-*)
		echo "unknown option: $1" >&2
		usage >&2
		exit 64
		;;
	*)
		if [[ -n $target ]]; then
			echo "target already specified: $target (saw '$1')" >&2
			exit 64
		fi
		target="$1"
		shift
		;;
	esac

done

if [[ -z $target ]]; then
	usage >&2
	exit 64
fi

if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
	echo "duplicati-r2-repair.sh must be run as root" >&2
	exit 77
fi

config_path="${DUPLICATI_R2_CONFIG:-/run/duplicati-r2/config.json}"

if [[ ! -r $config_path ]]; then
	echo "unable to read Duplicati config at $config_path" >&2
	exit 66
fi

if ! jq -e --arg slug "$target" '.targets[$slug]' "$config_path" >/dev/null 2>&1; then
	echo "target '$target' not found in $config_path" >&2
	exit 66
fi

target_json=$(jq --arg slug "$target" -c '.targets[$slug]' "$config_path")

env_file=$(jq -r --arg slug "$target" '.targets[$slug].environmentFile // .environmentFile // "/etc/duplicati/r2.env"' "$config_path")

if [[ ! -f $env_file ]]; then
	echo "missing environment file $env_file" >&2
	exit 66
fi

bucket=$(jq -r --arg slug "$target" '.targets[$slug].bucket // .bucket // "duplicati-nixos-backups"' "$config_path")
dest_subpath=$(jq -r '.destSubpath // empty' <<<"$target_json")
[[ -n $dest_subpath ]] || dest_subpath="$target"
state_dir=$(jq -r --arg slug "$target" '.targets[$slug].stateDir // .stateDir // "/var/lib/duplicati-r2"' "$config_path")
manifest_hostname=$(jq -r '.hostname // empty' "$config_path")

db_slug=$(jq -rn --arg s "$target" '$s | gsub("[^A-Za-z0-9_\\-]"; "-")')
db_path="${state_dir}/duplicati-r2-${db_slug}.sqlite"

hostname_value="$manifest_hostname"
if [[ -z ${hostname_value:-} ]]; then
	if [[ -n ${DEFAULT_HOSTNAME:-} ]]; then
		hostname_value="$DEFAULT_HOSTNAME"
	else
		hostname_value=$(hostname --short 2>/dev/null || hostname 2>/dev/null || echo duplicati)
	fi
fi

declare -a extra_args_raw=()
args_file=$(mktemp)
trap 'rm -f "$args_file"' EXIT
# NUL delimiters preserve newlines in arguments; Bash cannot represent NULs.
if ! jq -j '
  .extraArgs | if . == null then [] else . end
  | if type != "array" then error("expected an array of strings")
    elif any(.[]; type != "string") then error("expected string elements")
    elif any(.[]; contains("\u0000")) then error("NUL in argument")
    else .[] | ., "\u0000" end
' <<<"$target_json" >"$args_file"; then
	echo "invalid extraArgs for target '$target': expected an array of strings without NUL" >&2
	exit 78
fi
if ! mapfile -d '' -t extra_args_raw <"$args_file"; then
	echo "unable to read extraArgs for target '$target'" >&2
	exit 78
fi
rm -f "$args_file"
trap - EXIT
declare -a extra_args=()
for arg in "${extra_args_raw[@]}"; do
	[[ -n $arg ]] && extra_args+=("$arg")
done

_duplicati_trim_ws() {
	local LC_ALL=C
	local raw=$1
	raw="${raw#"${raw%%[^ $'\t']*}"}"
	raw="${raw%"${raw##*[^ $'\t']}"}"
	printf '%s' "$raw"
}

# sops.templates renders raw KEY=value lines without shell quoting, so
# sourcing the file would expand $, strip \, fail on quotes, or execute
# metacharacters in passphrases. Match under LC_ALL=C so UTF-8 locales
# cannot widen [A-Za-z] or [[:space:]] to non-ASCII characters.
_duplicati_env_match() {
	local LC_ALL=C
	[[ $1 =~ ^[[:space:]]*(#.*)?$ ]] && return 2
	if [[ $1 =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
		_duplicati_env_export="${BASH_REMATCH[1]}"
		_duplicati_env_key="${BASH_REMATCH[2]}"
		_duplicati_env_val="${BASH_REMATCH[3]}"
		# Only a passphrase can hold outer blanks on purpose.
		if [[ $_duplicati_env_key != DUPLICATI_PASSPHRASE ]]; then
			_duplicati_env_val=$(_duplicati_trim_ws "$_duplicati_env_val")
		fi
		return 0
	fi
	return 1
}
while IFS= read -r _duplicati_env_line || [[ -n $_duplicati_env_line ]]; do
	_duplicati_env_line="${_duplicati_env_line%$'\r'}"
	_duplicati_env_rc=0
	_duplicati_env_match "$_duplicati_env_line" || _duplicati_env_rc=$?
	if [[ $_duplicati_env_rc -eq 2 ]]; then
		continue
	elif [[ $_duplicati_env_rc -eq 0 ]]; then
		if [[ -n $_duplicati_env_export ]]; then
			export -- "$_duplicati_env_key=$_duplicati_env_val"
		else
			printf -v "$_duplicati_env_key" '%s' "$_duplicati_env_val"
		fi
	else
		echo "malformed line in environment file $env_file" >&2
		exit 78
	fi
done <"$env_file"

if [[ -z ${AWS_ACCESS_KEY_ID:-} || -z ${AWS_SECRET_ACCESS_KEY:-} ]]; then
	echo "AWS credentials missing in $env_file" >&2
	exit 78
fi

if [[ -z $(_duplicati_trim_ws "${DUPLICATI_PASSPHRASE:-}") ]]; then
	echo "DUPLICATI_PASSPHRASE missing in $env_file" >&2
	exit 78
fi

export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
export AUTH_USERNAME="$AWS_ACCESS_KEY_ID" AUTH_PASSWORD="$AWS_SECRET_ACCESS_KEY"
export DUPLICATI_PASSPHRASE PASSPHRASE="$DUPLICATI_PASSPHRASE"

endpoint_host=$(_duplicati_trim_ws "${R2_S3_ENDPOINT:-}")
r2_account_id=$(_duplicati_trim_ws "${R2_ACCOUNT_ID:-}")
if [[ -z $endpoint_host && -n $r2_account_id ]]; then
	endpoint_host="$r2_account_id.r2.cloudflarestorage.com"
fi

trimmed_endpoint_url=$(_duplicati_trim_ws "${R2_S3_ENDPOINT_URL:-}")
if [[ -n $trimmed_endpoint_url ]]; then
	export AWS_ENDPOINT_URL="$trimmed_endpoint_url"
elif [[ -n $endpoint_host ]]; then
	export AWS_ENDPOINT_URL="https://${endpoint_host}"
elif [[ -n ${AWS_ENDPOINT_URL:-} && ${AWS_ENDPOINT_URL@a} == *x* ]]; then
	trimmed_aws_endpoint_url=$(_duplicati_trim_ws "$AWS_ENDPOINT_URL")
	export AWS_ENDPOINT_URL="$trimmed_aws_endpoint_url"
fi

if [[ -z ${AWS_REGION:-} && -z ${AWS_DEFAULT_REGION:-} ]]; then
	if [[ -n ${R2_REGION:-} ]]; then
		export AWS_REGION="$R2_REGION" AWS_DEFAULT_REGION="$R2_REGION"
	else
		export AWS_REGION=auto AWS_DEFAULT_REGION=auto
	fi
fi

encoded_subpath=$(jq -rn --arg s "$dest_subpath" '$s | @uri')

_duplicati_extract_endpoint_host() {
	local LC_ALL=C
	local raw
	raw=$(_duplicati_trim_ws "$1")
	# Strip http(s):// case-insensitively, reject other schemes, drop path,
	# query, and fragment suffixes, and accept only host[:port] or [ipv6][:port].
	if [[ $raw =~ ^[Hh][Tt][Tt][Pp][Ss]?://(.*)$ ]]; then
		raw="${BASH_REMATCH[1]}"
	elif [[ $raw =~ ^[A-Za-z0-9+.-]*:// ]]; then
		return 0
	fi
	raw="${raw%%[/?#]*}"
	if [[ $raw =~ ^\[[0-9A-Fa-f:.]+\](:[0-9]+)?$ || $raw =~ ^[^][[:space:]\&@:/]+(:[0-9]+)?$ ]]; then
		printf '%s' "$raw"
	fi
}

server_host="$endpoint_host"
# Match the backup producer before applying the URL-only fallbacks.
if [[ -z $server_host ]]; then
	server_host=$(_duplicati_extract_endpoint_host "${trimmed_endpoint_url:-${AWS_ENDPOINT_URL:-}}")
fi
if [[ -z $server_host ]]; then
	echo "R2 endpoint missing: set R2_S3_ENDPOINT, R2_ACCOUNT_ID, R2_S3_ENDPOINT_URL, or AWS_ENDPOINT_URL" >&2
	exit 78
fi
server_param="&s3-server-name=${server_host}"

dest="s3://${bucket}/${hostname_value}/${encoded_subpath}?use-ssl=true&s3-ext-disablehostprefixinjection=true&s3-disable-chunk-encoding=true&s3-client=minio${server_param}"

echo "Target         : ${target}"
echo "Config         : ${config_path}"
echo "Environment    : ${env_file}"
echo "Database       : ${db_path}"
echo "Destination    : ${dest}"
if [[ ${#extra_args[@]} -gt 0 ]]; then
	printf 'Extra args     : %s\n' "${extra_args[*]}"
fi
if [[ ${#passthrough[@]} -gt 0 ]]; then
	printf 'CLI passthrough: %s\n' "${passthrough[*]}"
fi

# modules/services/_duplicati-r2-target-setup.sh takes the same lock for backup and verify units.
lock_dir="${DUPLICATI_R2_LOCK_DIR:-/run/duplicati-r2/locks}"
install -d -m 0700 "$lock_dir"
exec 9>>"$lock_dir/$db_slug.lock"
if ! flock --nonblock 9; then
	echo "Waiting for another operation on ${target} to finish." >&2
	flock 9
fi

common_args=("$dest" "--dbpath=${db_path}")
for arg in "${extra_args[@]}"; do
	if "$list_broken"; then
		case "${arg%%=*}" in
		--[iI][nN][cC][lL][uU][dD][eE] | --[eE][xX][cC][lL][uU][dD][eE]) continue ;;
		esac
	fi
	common_args+=("$arg")
done
[[ ${#passthrough[@]} -gt 0 ]] && common_args+=("${passthrough[@]}")

run_cli() {
	local subcommand=$1
	shift
	echo
	echo ">>> duplicati-cli ${subcommand} ..."
	duplicati-cli "$subcommand" "$@"
}

print_summary_if_present() {
	local file=$1
	local summary
	summary=$(grep -E 'Found .*broken|Found .*missing remote files|Missing file:' "$file" || true)
	if [[ -n $summary ]]; then
		echo "$summary"
	fi
}

if "$list_broken"; then
	list_args=("${common_args[@]}" "--console-log-level=${log_level}")
	tmp=$(mktemp)
	trap 'rm -f "$tmp"' EXIT
	echo
	echo ">>> duplicati-cli list-broken-files ..."
	set +e
	duplicati-cli list-broken-files "${list_args[@]}" | tee "$tmp"
	status=$?
	set -e
	if [[ $status -ne 0 ]]; then
		echo "duplicati-cli list-broken-files failed with exit code $status" >&2
		rm -f "$tmp"
		trap - EXIT
		exit $status
	fi
	print_summary_if_present "$tmp"
	rm -f "$tmp"
	trap - EXIT
fi

if "$purge_broken"; then
	purge_args=("${common_args[@]}" "--console-log-level=${log_level}")
	tmp=$(mktemp)
	trap 'rm -f "$tmp"' EXIT
	echo
	echo ">>> duplicati-cli purge-broken-files ..."
	set +e
	duplicati-cli purge-broken-files "${purge_args[@]}" | tee "$tmp"
	status=$?
	set -e
	if [[ $status -ne 0 ]]; then
		echo "duplicati-cli purge-broken-files failed with exit code $status" >&2
		rm -f "$tmp"
		trap - EXIT
		exit $status
	fi
	print_summary_if_present "$tmp"
	rm -f "$tmp"
	trap - EXIT
else
	if ! "$list_broken"; then
		repair_args=("${common_args[@]}")
		if "$rebuild_dblocks"; then
			repair_args+=("--rebuild-missing-dblock-files=true")
		fi
		run_cli repair "${repair_args[@]}"
	fi
fi
