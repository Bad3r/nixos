# shellcheck shell=bash
# Runs in front of _duplicati-r2-backup.sh and _duplicati-r2-verify.sh: resolves the
# target, credentials, destination and database that they share.
# shellcheck disable=SC2034
set -euo pipefail

config_path="${DUPLICATI_R2_CONFIG:?DUPLICATI_R2_CONFIG not set}"
slug="${DUPLICATI_R2_TARGET:?DUPLICATI_R2_TARGET not set}"

if [ ! -s "$config_path" ]; then
	echo "Duplicati R2: config $config_path not found or empty" >&2
	exit 1
fi

target_json=$(jq --arg slug "$slug" -c '.targets[$slug] // empty' "$config_path")
if [ -z "$target_json" ] || [ "$target_json" = "null" ]; then
	echo "Duplicati R2: unknown target $slug" >&2
	exit 1
fi

dest_subpath=$(jq -r '.destSubpath // empty' <<<"$target_json")
if [ -z "$dest_subpath" ]; then
	dest_subpath="$slug"
fi

mapfile -d "" -t extra_args < <(jq --raw-output0 '
  .extraArgs
  | if . == null then empty
    elif type == "array" and all(.[]; type == "string") then .[] | select(. != "")
    else error("expected an array of strings") end
' <<<"$target_json")
# mapfile succeeds on the partial list of a jq that failed.
if ! wait "$!"; then
	echo "Duplicati R2: invalid extraArgs for target $slug: expected an array of strings without NUL" >&2
	exit 1
fi

state_dir=$(jq -r '.stateDir // empty' <<<"$target_json")
if [ -z "$state_dir" ]; then
	state_dir=$(jq -r '.stateDir // empty' "$config_path")
fi
if [ -z "$state_dir" ] || [ "$state_dir" = "null" ]; then
	state_dir="${DUPLICATI_R2_DEFAULT_STATE_DIR:-/var/lib/duplicati-r2}"
fi

env_file=$(jq -r '.environmentFile // empty' "$config_path")
if [ -z "$env_file" ] || [ "$env_file" = "null" ]; then
	env_file="${DUPLICATI_R2_DEFAULT_ENV_FILE:-/etc/duplicati/r2.env}"
fi
if [ ! -f "$env_file" ]; then
	echo "Duplicati R2: missing environment file $env_file" >&2
	exit 1
fi

bucket=$(jq -r '.bucket // empty' "$config_path")
if [ -z "$bucket" ] || [ "$bucket" = "null" ]; then
	bucket="${DUPLICATI_R2_DEFAULT_BUCKET:-duplicati-nixos-backups}"
fi

manifest_hostname=$(jq -r '.hostname // empty' "$config_path")
if [ -n "$manifest_hostname" ] && [ "$manifest_hostname" != "null" ]; then
	hostname="$manifest_hostname"
elif [ -n "${DEFAULT_HOSTNAME:-}" ]; then
	hostname="${DEFAULT_HOSTNAME}"
else
	hostname=$(hostname --short 2>/dev/null || hostname 2>/dev/null || echo duplicati)
fi

mkdir -p "$state_dir"

db_slug=$(jq -nr --arg s "$slug" '$s | gsub("[^A-Za-z0-9_\\-]"; "-")')
db_path="$state_dir/duplicati-r2-$db_slug.sqlite"

# Backup, verification, scripts/duplicati-r2-repair.sh and
# scripts/duplicati/duplicati-r2-restore.sh use the same database. The
# directory is root-only, because anyone who can open a lock can hold it.
lock_dir="${DUPLICATI_R2_LOCK_DIR:-/run/duplicati-r2/locks}"
install -d -m 0700 "$lock_dir"
exec 9>>"$lock_dir/$db_slug.lock"
if ! flock --nonblock 9; then
	echo "Duplicati R2: waiting for another operation on target $slug" >&2
	flock 9
fi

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
	[[ "$1" =~ ^[[:space:]]*(#.*)?$ ]] && return 2
	if [[ "$1" =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
		_duplicati_env_export="${BASH_REMATCH[1]}"
		_duplicati_env_key="${BASH_REMATCH[2]}"
		_duplicati_env_val="${BASH_REMATCH[3]}"
		# Only a passphrase can hold outer blanks on purpose.
		if [ "$_duplicati_env_key" != DUPLICATI_PASSPHRASE ]; then
			_duplicati_env_val=$(_duplicati_trim_ws "$_duplicati_env_val")
		fi
		return 0
	fi
	return 1
}
while IFS= read -r _duplicati_env_line || [ -n "$_duplicati_env_line" ]; do
	_duplicati_env_line="${_duplicati_env_line%$'\r'}"
	_duplicati_env_rc=0
	_duplicati_env_match "$_duplicati_env_line" || _duplicati_env_rc=$?
	if [ "$_duplicati_env_rc" -eq 2 ]; then
		continue
	elif [ "$_duplicati_env_rc" -eq 0 ]; then
		if [ -n "$_duplicati_env_export" ]; then
			export -- "$_duplicati_env_key=$_duplicati_env_val"
		else
			printf -v "$_duplicati_env_key" '%s' "$_duplicati_env_val"
		fi
	else
		echo "Duplicati R2: malformed line in environment file $env_file" >&2
		exit 1
	fi
done <"$env_file"

if [ -z "${AWS_ACCESS_KEY_ID:-}" ] || [ -z "${AWS_SECRET_ACCESS_KEY:-}" ]; then
	echo "Duplicati R2: AWS credentials missing" >&2
	exit 1
fi

endpoint_host=$(_duplicati_trim_ws "${R2_S3_ENDPOINT:-}")
r2_account_id=$(_duplicati_trim_ws "${R2_ACCOUNT_ID:-}")
if [ -z "$endpoint_host" ] && [ -n "$r2_account_id" ]; then
	endpoint_host="$r2_account_id.r2.cloudflarestorage.com"
fi

trimmed_endpoint_url=$(_duplicati_trim_ws "${R2_S3_ENDPOINT_URL:-}")
if [ -n "$trimmed_endpoint_url" ]; then
	export AWS_ENDPOINT_URL="$trimmed_endpoint_url"
elif [ -n "$endpoint_host" ]; then
	export AWS_ENDPOINT_URL="https://$endpoint_host"
elif [ -n "${AWS_ENDPOINT_URL:-}" ] && [[ ${AWS_ENDPOINT_URL@a} == *x* ]]; then
	trimmed_aws_endpoint_url=$(_duplicati_trim_ws "$AWS_ENDPOINT_URL")
	export AWS_ENDPOINT_URL="$trimmed_aws_endpoint_url"
fi

export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
export AUTH_USERNAME="$AWS_ACCESS_KEY_ID"
export AUTH_PASSWORD="$AWS_SECRET_ACCESS_KEY"

if [ -z "${AWS_REGION:-}" ] && [ -z "${AWS_DEFAULT_REGION:-}" ]; then
	if [ -n "${R2_REGION:-}" ]; then
		export AWS_REGION="${R2_REGION}"
		export AWS_DEFAULT_REGION="${R2_REGION}"
	else
		export AWS_REGION=auto
		export AWS_DEFAULT_REGION=auto
	fi
fi

encoded_subpath=$(jq -nr --arg s "$dest_subpath" '$s | @uri')

_duplicati_extract_endpoint_host() {
	local LC_ALL=C
	local raw
	raw=$(_duplicati_trim_ws "$1")
	# Strip http(s):// case-insensitively, reject other schemes, drop path,
	# query, and fragment suffixes, and accept only host[:port] or [ipv6][:port].
	if [[ "$raw" =~ ^[Hh][Tt][Tt][Pp][Ss]?://(.*)$ ]]; then
		raw="${BASH_REMATCH[1]}"
	elif [[ "$raw" =~ ^[A-Za-z0-9+.-]*:// ]]; then
		return 0
	fi
	raw="${raw%%[/?#]*}"
	if [[ "$raw" =~ ^\[[0-9A-Fa-f:.]+\](:[0-9]+)?$ || "$raw" =~ ^[^][[:space:]\&@:/]+(:[0-9]+)?$ ]]; then
		printf '%s' "$raw"
	fi
}

server_host="$endpoint_host"
if [ -z "$server_host" ]; then
	server_host=$(_duplicati_extract_endpoint_host "${trimmed_endpoint_url:-${AWS_ENDPOINT_URL:-}}")
fi
if [ -z "$server_host" ]; then
	echo "Duplicati R2: R2 endpoint missing" >&2
	exit 1
fi
server_param="&s3-server-name=$server_host"

dest="s3://$bucket/$hostname/$encoded_subpath?use-ssl=true&s3-ext-disablehostprefixinjection=true&s3-disable-chunk-encoding=true&s3-client=minio${server_param}"

if [ -z "$(_duplicati_trim_ws "${DUPLICATI_PASSPHRASE:-}")" ]; then
	echo "Duplicati R2: DUPLICATI_PASSPHRASE missing from environment" >&2
	exit 1
fi
export PASSPHRASE="${DUPLICATI_PASSPHRASE}"

# If stateDirReadableBy is configured, the directory carries named-user
# ACL entries plus an explicit m::r-x mask. SQLite databases that
# duplicati-cli created or rotated during this run inherit the default
# ACL but the kernel filters the inherited mask through the file's
# create-mode group bits (0 for mode 0600), collapsing it to ---. The
# tmpfiles A+ rule on <stateDir>/*/* only fires at activation, so the
# gap is bridged here by reapplying m::r-x and the inherited
# u:<user>:rX whenever named-user grants are present.
restore_state_dir_acl() {
	if getfacl --omit-header -p "$state_dir" 2>/dev/null |
		grep -qE '^(default:)?user:[^:]+:'; then
		setfacl -R -m m::r-x "$state_dir" || true
	fi
}
