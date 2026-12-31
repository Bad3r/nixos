#!/usr/bin/env bash
set -euo pipefail
umask 077

usage() {
	cat <<'USAGE'
Usage: duplicati-r2-restore.sh [OPTIONS] <target> <regex> [-- <duplicati-cli args>]

Restore files from a duplicati-r2 target whose paths match a POSIX regex.
The regex is auto-wrapped as duplicati's bracketed-regex filter form and
paired with a catch-all --exclude=*, so '.*\.torrent$' becomes:
  --include='[.*\.torrent$]' --exclude='*'
Without the paired exclude, Duplicati includes non-matching files by default.

Required positionals:
  <target>                 Target key in the runtime manifest.
  <regex>                  POSIX (ERE) regex matched against full source paths.

Options:
  --dry-run                Compute matching files, dblocks, plaintext bytes,
                           and encrypted-fetch ceiling. Read-only against the
                           per-target SQLite. No restore, no network I/O.
                           Waits for any other operation on the target.
  --restore-path <dir>     Output directory.
                           Default: /tmp/duplicati-restore/<target>-<utc-ts>
                           A pre-existing non-empty directory is refused
                           unless --force is given. Parent directories this
                           run creates are made traversable (0711); for the
                           default path the parent's mode is set to 0711 even
                           when it already exists. A restore directory this
                           run creates, or finds already empty, is set to
                           0700; under --force the pre-existing directory's
                           own mode is left untouched. While the restore runs,
                           .duplicati-restore-marker.* entries are created
                           directly under this path for the lock and timestamp
                           scope, then removed on exit. An untrappable death
                           (SIGKILL, power loss) leaves them behind, and the
                           next run refuses with exit 64 until the lock
                           directory is removed by hand.
  --chown <user:group>     Chown applied to the entries written during the
                           restore (files restored, directories created),
                           selected by ctime rather than by asking duplicati,
                           so pre-existing content is left alone unless
                           another process writes to it while the restore
                           runs. The --restore-path root is included only when
                           the restore created it or found it empty.
                           Default: vx:users.
                           Pass 'none' to skip the chown step.
  --force                  Allow restoring into a pre-existing non-empty
                           --restore-path. Restored entries can overwrite
                           files there (per --overwrite). The chown/chmod pass
                           is scoped by ctime, so anything another process
                           writes into the tree while the restore runs is
                           swept in as well; quiesce other writers on the
                           target first.
  --version <n>            Snapshot version (0=latest, 1=second-latest, ...).
                           Mutually exclusive with --time.
  --time <iso>             Snapshot time as ISO-8601. Selects the most recent
                           snapshot at or before the given time. Mutually
                           exclusive with --version.
  --overwrite <bool>       Default: true. Pass false to keep timestamped copies.
  --log-level <level>      duplicati-cli console log level. Default: Information.
  -h, --help               Print this help and exit.
  --                       End of options. Remainder is passed to duplicati-cli.

Environment variables:
  DUPLICATI_R2_CONFIG      Override path to /run/duplicati-r2/config.json.
  DUPLICATI_R2_LOG_LEVEL   Default for --log-level.
  DUPLICATI_R2_LOCK_DIR    Override directory of the per-target locks
                           (default: /run/duplicati-r2/locks).

Exit codes:
  0    success (or dry-run completed)
  64   usage error (bad arguments, mutually exclusive options, bad regex,
       --restore-path is a symlink or not a directory, its parent is a symlink,
       the default restore parent is not root-owned, pre-existing non-empty
       --restore-path without --force, --chown user or group unresolvable,
       another restore already holds --restore-path)
  66   manifest, env file, or db unreadable; target missing or disabled;
       R2 endpoint missing or invalid;
       fileset selector, timestamp, or scan query failed;
       fileset scan filter failed to write the matching-ID file;
       impact-analysis query failed or returned non-numeric output;
       --restore-path timestamps too coarse to scope the ownership pass;
       pre-existing directories under --restore-path could not be inventoried;
       --restore-path emptiness could not be determined;
       restore parent or --restore-path could not be created;
       restore parent's mode could not be set;
       --restore-path's mode could not be set;
       the scope directory, scope probe, restore marker, or marker probe
       could not be created;
       the restore lock could not be created
  75   restore completed but the ownership/permission pass was incomplete
  77   not running as root
  78   missing credentials or a malformed line in env file, or invalid
       manifest extraArgs
  127  required command not found
  *    duplicati-cli exit code on failure

Notes on regex semantics:
  The script accepts POSIX ERE for the dry-run scan (matched in awk) and
  passes the same string to duplicati as a bracketed filter, which duplicati
  interprets via .NET regex. POSIX ERE and .NET regex are identical for
  common patterns (.*, ?, |, anchors, character classes); they diverge on
  advanced features (lookahead, named groups, etc.). Stick to the common
  subset for both engines to agree.

Examples:
  # Dry-run impact analysis: how many files match, how many dblocks must
  # be fetched, and how many encrypted bytes that ceiling represents.
  sudo ./duplicati-r2-restore.sh --dry-run bankdata '.*\.torrent$'

  # Restore .torrent files into the populated /data/torrent tree. --force
  # acknowledges the pre-existing content. chown/chmod is ctime-scoped, so
  # quiesce other writers on this tree first.
  sudo ./duplicati-r2-restore.sh \
    --restore-path /data/torrent \
    --chown vx:users \
    --force \
    bankdata '.*\.torrent$'

  # Restore from a specific snapshot version.
  sudo ./duplicati-r2-restore.sh --version 1 bankdata '.*\.pdf$'

  # Restore from a snapshot at or before a given time.
  sudo ./duplicati-r2-restore.sh --time 2026-04-01T00:00:00Z bankdata '.*'

  # Pass extra args through to duplicati-cli.
  sudo ./duplicati-r2-restore.sh bankdata '.*' -- --restore-permissions=true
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
require_cmd sqlite3
require_cmd grep
require_cmd awk
require_cmd wc
require_cmd find
require_cmd flock
require_cmd install
require_cmd numfmt
require_cmd hostname
require_cmd date
require_cmd mktemp
require_cmd mkdir
require_cmd sort
require_cmd comm
require_cmd xargs
require_cmd sleep
require_cmd dirname
require_cmd rmdir
require_cmd rm
require_cmd chown
require_cmd chmod

human_bytes() {
	local n=${1:-0}
	numfmt --to=iec-i --suffix=B --format='%.1f' "$n" 2>/dev/null || echo "${n}B"
}

dry_run=false
force=false
restore_path=""
chown_spec="vx:users"
version_arg=""
time_arg=""
overwrite="true"
log_level="${DUPLICATI_R2_LOG_LEVEL:-Information}"
slug=""
user_regex=""
declare -a passthrough=()
declare -a positional=()

while [[ $# -gt 0 ]]; do
	case "$1" in
	--dry-run)
		dry_run=true
		shift
		;;
	--force)
		force=true
		shift
		;;
	--restore-path)
		restore_path=$2
		shift 2
		;;
	--restore-path=*)
		restore_path=${1#*=}
		shift
		;;
	--chown)
		chown_spec=$2
		shift 2
		;;
	--chown=*)
		chown_spec=${1#*=}
		shift
		;;
	--version)
		version_arg=$2
		shift 2
		;;
	--version=*)
		version_arg=${1#*=}
		shift
		;;
	--time)
		time_arg=$2
		shift 2
		;;
	--time=*)
		time_arg=${1#*=}
		shift
		;;
	--overwrite)
		overwrite=$2
		shift 2
		;;
	--overwrite=*)
		overwrite=${1#*=}
		shift
		;;
	--log-level)
		log_level=$2
		shift 2
		;;
	--log-level=*)
		log_level=${1#*=}
		shift
		;;
	-h | --help)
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
		positional+=("$1")
		shift
		;;
	esac
done

if [[ ${#positional[@]} -ne 2 ]]; then
	echo "expected exactly two positional args (target and regex), got ${#positional[@]}" >&2
	usage >&2
	exit 64
fi

slug=${positional[0]}
user_regex=${positional[1]}

if [[ -z $slug ]]; then
	echo "target must not be empty" >&2
	exit 64
fi

if [[ -z $user_regex ]]; then
	echo "regex must not be empty" >&2
	exit 64
fi

if [[ -n $version_arg && -n $time_arg ]]; then
	echo "--version and --time are mutually exclusive" >&2
	exit 64
fi

if [[ -n $version_arg && ! $version_arg =~ ^[0-9]+$ ]]; then
	echo "--version must be a non-negative integer, got '$version_arg'" >&2
	exit 64
fi

# Validate regex up front so we exit before any privileged action.
regex_err=$(printf '' | grep -E -- "$user_regex" 2>&1 >/dev/null) || true
if [[ -n $regex_err ]]; then
	echo "invalid POSIX regex: $regex_err" >&2
	exit 64
fi

if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
	echo "duplicati-r2-restore.sh must be run as root" >&2
	exit 77
fi

config_path="${DUPLICATI_R2_CONFIG:-/run/duplicati-r2/config.json}"
if [[ ! -r $config_path ]]; then
	echo "unable to read Duplicati config at $config_path" >&2
	exit 66
fi

if ! jq -e --arg slug "$slug" '.targets[$slug]' "$config_path" >/dev/null 2>&1; then
	echo "target '$slug' not found in $config_path" >&2
	exit 66
fi

target_enabled=$(jq -r --arg slug "$slug" '.targets[$slug].enable | if . == null then true else . end' "$config_path")
if [[ $target_enabled != "true" ]]; then
	echo "target '$slug' is disabled (enable: $target_enabled). Refusing to restore." >&2
	echo "  To restore it, copy the manifest to a root-only file under /run, set enable: true there, and run:" >&2
	echo "    sudo env DUPLICATI_R2_CONFIG=<copy> $0 $slug ..." >&2
	echo "  Delete the copy afterwards: it is the decrypted manifest." >&2
	echo "  Do not enable the deployed target first: that starts its backup timer, and a backup can delete old versions under the target's retention rule." >&2
	exit 66
fi

target_json=$(jq --arg slug "$slug" -c '.targets[$slug]' "$config_path")

env_file=$(jq -r --arg slug "$slug" \
	'.targets[$slug].environmentFile // .environmentFile // "/etc/duplicati/r2.env"' \
	"$config_path")

if [[ ! -f $env_file ]]; then
	echo "missing environment file $env_file" >&2
	exit 66
fi

bucket=$(jq -r --arg slug "$slug" \
	'.targets[$slug].bucket // .bucket // "duplicati-nixos-backups"' \
	"$config_path")
dest_subpath=$(jq -r '.destSubpath // empty' <<<"$target_json")
[[ -n $dest_subpath ]] || dest_subpath="$slug"
state_dir=$(jq -r --arg slug "$slug" \
	'.targets[$slug].stateDir // .stateDir // "/var/lib/duplicati-r2"' \
	"$config_path")
manifest_hostname=$(jq -r '.hostname // empty' "$config_path")

db_slug=$(jq -rn --arg s "$slug" '$s | gsub("[^A-Za-z0-9_\\-]"; "-")')
db_path="${state_dir}/duplicati-r2-${db_slug}.sqlite"

hostname_value="$manifest_hostname"
if [[ -z ${hostname_value:-} ]]; then
	if [[ -n ${DEFAULT_HOSTNAME:-} ]]; then
		hostname_value="$DEFAULT_HOSTNAME"
	else
		hostname_value=$(hostname --short 2>/dev/null || hostname 2>/dev/null || echo duplicati)
	fi
fi

declare -a extra_args=()
mapfile -d '' -t extra_args < <(jq --raw-output0 '
  .extraArgs
  | if . == null then empty
    elif type == "array" and all(.[]; type == "string") then .[] | select(length > 0)
    else error("expected an array of strings") end
' <<<"$target_json")
# mapfile can reach EOF after jq emits a partial list.
if ! wait "$!"; then
	echo "invalid extraArgs for target '$slug': expected an array of strings without NUL" >&2
	exit 78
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

# duplicati's S3 backend reads creds from AUTH_USERNAME/AUTH_PASSWORD; without
# the alias it fails with S3NoAmzUserID despite the AWS_* vars being set.
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
export AUTH_USERNAME="$AWS_ACCESS_KEY_ID" AUTH_PASSWORD="$AWS_SECRET_ACCESS_KEY"
# duplicati-cli accepts --passphrase on the CLI or via the PASSPHRASE env var.
# Use the env var: cmdline args are world-readable via /proc/<pid>/cmdline.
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
elif [[ -n ${AWS_ENDPOINT_URL:-} ]]; then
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

server_name="$endpoint_host"
# Match the backup producer before applying the URL-only fallbacks.
if [[ -z $server_name ]]; then
	server_name=$(_duplicati_extract_endpoint_host "${trimmed_endpoint_url:-${AWS_ENDPOINT_URL:-}}")
fi
if [[ -z $server_name ]]; then
	echo "could not resolve R2 endpoint hostname (set R2_S3_ENDPOINT, R2_S3_ENDPOINT_URL, AWS_ENDPOINT_URL, or R2_ACCOUNT_ID)" >&2
	exit 66
fi

encoded_subpath=$(jq -rn --arg s "$dest_subpath" '$s | @uri')

# AWS S3 client + R2 quirk flags + connection-pool tunables.
# - s3-disable-chunk-encoding / s3-disable-payload-signing: R2 PUT-side
#   workarounds; harmless on read paths but protect implicit recreate writes.
# - s3-ext-disablehostprefixinjection: defensive against AWS-SDK's bucket
#   host-prefix logic for non-AWS endpoints.
# - s3-ext-buffersize=4194304: 4 MiB socket buffer; lifts single-stream
#   throughput on the R2 high-BDP path.
# - s3-ext-httpclientcachesize=4 + maxconnectionsperserver=8: gives the SDK
#   independent connection pools so concurrent requests use distinct sockets,
#   which restore's 8-deep pipeline can fan out over.
# s3-ext-forcepathstyle=true is auto-set inside S3Backend.cs for non-amazonaws
# hosts; no need to specify here.
dest="s3://${bucket}/${hostname_value}/${encoded_subpath}\
?use-ssl=true\
&s3-server-name=${server_name}\
&s3-client=aws\
&s3-disable-chunk-encoding=true\
&s3-disable-payload-signing=true\
&s3-ext-disablehostprefixinjection=true\
&s3-ext-buffersize=4194304\
&s3-ext-httpclientcachesize=4\
&s3-ext-maxconnectionsperserver=8"

restore_path_defaulted=false
if [[ -z $restore_path ]]; then
	ts=$(date -u +%Y%m%dT%H%M%SZ)
	restore_path="/tmp/duplicati-restore/${slug}-${ts}"
	restore_path_defaulted=true
fi

cat <<INFO
Target         : ${slug}
Config         : ${config_path}
Environment    : ${env_file}
Database       : ${db_path}
Bucket         : ${bucket}
Hostname       : ${hostname_value}
Destination    : ${dest}
Regex          : ${user_regex}
Restore path   : ${restore_path}
Chown          : ${chown_spec}
Log level      : ${log_level}
Overwrite      : ${overwrite}
INFO
[[ -n $version_arg ]] && echo "Version        : ${version_arg}"
[[ -n $time_arg ]] && echo "Time           : ${time_arg}"
if [[ ${#extra_args[@]} -gt 0 ]]; then
	printf 'Manifest extra : %s\n' "${extra_args[*]}"
fi
if [[ ${#passthrough[@]} -gt 0 ]]; then
	printf 'Passthrough    : %s\n' "${passthrough[*]}"
fi
echo

# modules/services/_duplicati-r2-target-setup.sh takes the same lock for backup
# and verify units.
lock_target() {
	local lock_dir="${DUPLICATI_R2_LOCK_DIR:-/run/duplicati-r2/locks}"
	install -d -m 0700 "$lock_dir"
	exec 9>>"$lock_dir/$db_slug.lock"
	if ! flock --nonblock 9; then
		echo "Waiting for another operation on ${slug} to finish." >&2
		flock 9
	fi
}

# === Dry-run path ===
if "$dry_run"; then
	if [[ -z $version_arg && -n $time_arg ]]; then
		epoch=$(date -d "$time_arg" +%s 2>/dev/null) || {
			echo "could not parse --time '$time_arg'" >&2
			exit 64
		}
	fi

	# The queries below each see their own state of the database.
	lock_target
	if [[ ! -r $db_path ]]; then
		echo "db not readable at $db_path -- cannot perform dry-run analysis" >&2
		echo "(without the local db, restore would trigger an implicit recreate)" >&2
		exit 66
	fi

	fileset_query_status=0
	if [[ -n $version_arg ]]; then
		fileset_id=$(sqlite3 -readonly "$db_path" "SELECT ID FROM Fileset ORDER BY Timestamp DESC LIMIT 1 OFFSET ${version_arg};") ||
			fileset_query_status=$?
	elif [[ -n $time_arg ]]; then
		fileset_id=$(sqlite3 -readonly "$db_path" "SELECT ID FROM Fileset WHERE Timestamp <= ${epoch} ORDER BY Timestamp DESC LIMIT 1;") ||
			fileset_query_status=$?
	else
		fileset_id=$(sqlite3 -readonly "$db_path" "SELECT ID FROM Fileset ORDER BY Timestamp DESC LIMIT 1;") ||
			fileset_query_status=$?
	fi
	if [[ $fileset_query_status -ne 0 ]]; then
		echo "fileset selector query failed (sqlite3 exit ${fileset_query_status}); db locked, corrupt, or schema drift?" >&2
		exit 66
	fi

	if [[ -z $fileset_id ]]; then
		echo "no fileset matched the version/time selector" >&2
		exit 66
	fi

	fileset_ts_status=0
	fileset_ts=$(sqlite3 -readonly "$db_path" "SELECT datetime(Timestamp, 'unixepoch') FROM Fileset WHERE ID = ${fileset_id};") ||
		fileset_ts_status=$?
	if [[ $fileset_ts_status -ne 0 ]]; then
		echo "fileset timestamp query failed (sqlite3 exit ${fileset_ts_status}); db locked, corrupt, or schema drift?" >&2
		exit 66
	fi
	echo "Fileset        : ID=${fileset_id} (${fileset_ts} UTC)"
	echo

	scratch=$(mktemp -d -t duplicati-restore-dryrun.XXXXXX)
	trap 'rm -rf "$scratch"' EXIT
	ids_file="${scratch}/ids.tsv"

	echo "Scanning fileset for matching paths..."
	set +e
	sqlite3 -readonly -ascii -noheader "$db_path" "
    SELECT f.ID, f.Path
    FROM File f
    JOIN FilesetEntry fse ON fse.FileID = f.ID
    WHERE fse.FilesetID = ${fileset_id};
  " | re="$user_regex" awk -v RS=$'\x1e' -F$'\x1f' '
    NF != 2 {
      if ($0 != "") {
        print "fileset scan output had an invalid record" > "/dev/stderr"
        exit 2
      }
      next
    }
    $2 ~ ENVIRON["re"] { print $1 }
  ' >"$ids_file"
	scan_stages=("${PIPESTATUS[@]}")
	set -e
	if [[ ${scan_stages[1]} -ne 0 ]]; then
		echo "fileset scan filter failed (awk exit ${scan_stages[1]}); invalid record framing, regex rejected by awk, or could not write '$ids_file'?" >&2
		exit 66
	fi
	if [[ ${scan_stages[0]} -ne 0 ]]; then
		echo "fileset scan query failed (sqlite3 exit ${scan_stages[0]}); db locked, corrupt, or schema drift?" >&2
		exit 66
	fi

	match_count=$(wc -l <"$ids_file" | awk '{print $1}')

	if [[ $match_count -eq 0 ]]; then
		echo "Files matched  : 0"
		echo
		echo "(no impact analysis run; no files match the regex)"
		exit 0
	fi

	# Keep the imported IDs in temp while the backup database is open read-only.
	# Capture output and status separately: a here-string read would succeed on
	# the empty line a failed sqlite3 leaves behind and report garbage counts as
	# a clean run.
	impact_status=0
	impact_output=$(
		sqlite3 -readonly -separator ' ' -noheader "$db_path" <<SQL
.bail on
CREATE TEMP TABLE matching_ids (ID INTEGER PRIMARY KEY);
.mode tabs
.import --schema temp "${ids_file}" matching_ids
-- A restore also fetches the timestamps and permissions of every match, which
-- are blocks of their own and often in another volume than the contents.
WITH matching_blocksets AS (
  SELECT f.BlocksetID
  FROM matching_ids m
  JOIN main.File f ON f.ID = m.ID
  UNION
  SELECT md.BlocksetID
  FROM matching_ids m
  JOIN main.File f         ON f.ID  = m.ID
  JOIN main.Metadataset md ON md.ID = f.MetadataID
),
matching_blocks AS (
  SELECT DISTINCT bk.VolumeID, rv.Name, rv.Size, rv.State
  FROM matching_blocksets ms
  JOIN main.BlocksetEntry be ON be.BlocksetID = ms.BlocksetID
  JOIN main.Block bk        ON bk.ID         = be.BlockID
  JOIN main.Remotevolume rv ON rv.ID         = bk.VolumeID
  WHERE rv.State IN ('Verified', 'Uploaded')
)
SELECT
  COALESCE((SELECT SUM(b.Length)
              FROM matching_ids m
              JOIN main.File f     ON f.ID = m.ID
              JOIN main.Blockset b ON b.ID = f.BlocksetID), 0),
  (SELECT COUNT(*) FROM matching_blocks),
  COALESCE((SELECT SUM(Size) FROM matching_blocks), 0),
  (SELECT COUNT(*) FROM matching_blocks WHERE State = 'Uploaded');
SQL
	) || impact_status=$?

	if [[ $impact_status -ne 0 ]]; then
		echo "impact analysis query failed (sqlite3 exit ${impact_status}); db locked, corrupt, or schema drift?" >&2
		exit 66
	fi

	read -r plaintext_bytes dblocks encrypted_bytes orphans <<<"$impact_output"

	if [[ ! ${plaintext_bytes:-} =~ ^[0-9]+$ || ! ${dblocks:-} =~ ^[0-9]+$ ||
		! ${encrypted_bytes:-} =~ ^[0-9]+$ || ! ${orphans:-} =~ ^[0-9]+$ ]]; then
		echo "impact analysis returned non-numeric output: '${impact_output}'" >&2
		exit 66
	fi

	printf 'Files matched  : %s\n' "$match_count"
	printf 'Plaintext bytes: %s (%s)\n' "$plaintext_bytes" "$(human_bytes "$plaintext_bytes")"
	printf 'Unique dblocks : %s\n' "$dblocks"
	printf 'Fetch ceiling  : %s (%s, encrypted)\n' "$encrypted_bytes" "$(human_bytes "$encrypted_bytes")"

	if [[ ${orphans:-0} -gt 0 ]]; then
		echo
		echo "WARNING: ${orphans} of the matched dblocks have State='Uploaded' (not yet 'Verified')."
		echo "  These can 404 on R2 if multipart uploads were aborted before completion."
		echo "  See docs/apps/duplicati/recovery.md for the multipart-orphan signature."
	fi

	exit 0
fi

# === Real-run path ===

# Only content the restore must not disturb makes the path "populated". An
# existing but empty directory has nothing to protect, so its root still gets
# the chown/chmod below; otherwise a `mkdir` beforehand would leave the target
# root-owned and unusable by --chown's user.
restore_path_populated=false
probe_restore_path() {
	local probe_status=0
	local probe_hit

	# find -P treats a symlink start point as empty, so recheck after the lock
	# is held before the probe result can clear the --force gate.
	if [[ -L $restore_path ]]; then
		echo "--restore-path must not be a symlink: $restore_path" >&2
		echo "  It was created or replaced while this run was starting." >&2
		exit 64
	fi
	probe_hit=$(find "$restore_path" -mindepth 1 ! -name '.duplicati-restore-marker.*' -print -quit) ||
		probe_status=$?
	if [[ $probe_status -ne 0 ]]; then
		echo "could not determine whether '$restore_path' is empty (find exited ${probe_status})." >&2
		echo "  Reading it as empty would skip the --force refusal and hand the root to the" >&2
		echo "  post-restore chown/chmod, so refusing before the restore starts." >&2
		exit 66
	fi
	if [[ -n $probe_hit ]]; then
		restore_path_populated=true
	fi
}

# Trailing slashes are stripped before the symlink test: pathname resolution
# applies the slash first, so [[ -L /data/torrent/ ]] lstats the referent and
# reports false, walking straight past the refusal below. Normalizing here also
# keeps the --restore-path= value handed to duplicati in one form.
while [[ $restore_path == */ && ${#restore_path} -gt 1 ]]; do
	restore_path=${restore_path%/}
done
# A symlink target would be scanned and written through inconsistently: find
# defaults to -P and reports the link as empty, so the populated guard, the
# directory inventory, and the scoped passes all see nothing, while the root
# chown/chmod have no -h and follow the link onto the real tree. Refuse rather
# than resolve, so the operator names the tree the restore actually writes to.
# -L is tested before -e because -e is false for a dangling link, which would
# otherwise reach mkdir -p and fail there with "File exists".
if [[ -L $restore_path ]]; then
	echo "--restore-path must not be a symlink: $restore_path" >&2
	echo "  Pass the resolved directory so the scoping scans and the root chown/chmod" >&2
	echo "  operate on the same tree the restore writes to." >&2
	exit 64
fi
if [[ -e $restore_path ]]; then
	if [[ ! -d $restore_path ]]; then
		echo "--restore-path exists and is not a directory: $restore_path" >&2
		exit 64
	fi
	# A marker orphaned by an untrappable death (SIGKILL, power loss) is this
	# script's own debris, not content to protect. Counting it would make a
	# directory the script created and emptied read as populated, so the rerun
	# would demand --force and then skip the root chown/chmod that a freshly
	# created path is supposed to get.
	# Ignoring them is not the same as cleaning them up, and cleanup_scope only
	# unlinks the marker this run created. Removing the rest here would break a
	# concurrent run against the same path, so say they are there instead.
	#
	# Held lock means those markers belong to a live run, not to a dead one, and
	# this note tells the operator to delete them. Doing that under a running
	# restore removes its marker, so its -cnewer scans fail and both passes get an
	# empty list: the very outcome the paragraph above declines to cause. Stay
	# quiet and let the lock refusal below report the real situation.
	if [[ ! -d ${restore_path}/.duplicati-restore-marker.lock ]] &&
		[[ -n $(find "$restore_path" -mindepth 1 -maxdepth 1 -name '.duplicati-restore-marker.*' -print -quit) ]]; then
		echo "NOTE: orphaned restore markers are present under '$restore_path'." >&2
		echo "  They are ignored by the emptiness check and are not removed automatically;" >&2
		echo "  delete .duplicati-restore-marker.* by hand once no restore is running." >&2
	fi
	probe_restore_path
	if [[ $restore_path_populated == true && $force != true ]]; then
		echo "refusing: --restore-path '$restore_path' already exists and is not empty." >&2
		echo "  A restore into it can overwrite files (per --overwrite) and the post-restore" >&2
		echo "  ownership/permission pass would mix with pre-existing content." >&2
		echo "  Re-run with --force to accept that, or pass a fresh directory." >&2
		exit 64
	fi
fi

# umask 077 masks every directory mkdir -p creates, intermediates included, so
# the default /tmp/duplicati-restore/<target>-<ts> would leave the container at
# 0700 root:root and block --chown's user from traversing to its own restore.
# Only the intermediates are widened; the leaf holds the restored data and
# stays 0700 for the whole run rather than being re-tightened at the end.
# 066 grants traverse without read, so 0711: --chown's user reaches a path it
# was told, and a shared /tmp does not expose the <target>-<ts> names to a listing.
#
# The leaf refusal above does not cover the parent, and mkdir -p resolves
# symlinks in every component: a parent pre-created as a symlink is entered
# silently and the whole restore lands wherever it points.
restore_parent=$(dirname "$restore_path")
if [[ -L $restore_parent ]]; then
	echo "--restore-path parent must not be a symlink: $restore_parent" >&2
	echo "  mkdir -p follows it, so the restore would be written outside --restore-path." >&2
	exit 64
fi
if ! (umask 066 && mkdir -p "$restore_parent"); then
	echo "could not create restore parent '$restore_parent'; mkdir's diagnostic is above." >&2
	exit 66
fi
# Re-test after the create. A link planted between the test above and this call
# is entered silently by mkdir -p, and everything downstream dereferences: -O
# would stat a root-owned target and pass, chmod 0711 would land on that target
# rather than on a container of ours, and the leaf would be created on the far
# side. Retesting here is decisive, because an attacker who cannot create a
# root-owned real directory has no substitution left, and once mkdir -p has put
# one under a sticky /tmp they cannot unlink or rename it either.
if [[ -L $restore_parent ]]; then
	echo "--restore-path parent must not be a symlink: $restore_parent" >&2
	echo "  It was created or replaced while this run was starting." >&2
	exit 64
fi
# Only the default path gets the ownership check. Its parent is a fixed name
# under a world-writable /tmp, so any local user can own it before a root run
# and then swap the leaf. An explicit --restore-path is the operator's choice
# and may legitimately sit under a tree they own rather than root.
if [[ $restore_path_defaulted == true ]]; then
	if [[ ! -O $restore_parent ]]; then
		echo "refusing: default restore parent '$restore_parent' is not root-owned." >&2
		echo "  A local user controlling it can redirect this root-run restore elsewhere." >&2
		echo "  Remove it, or pass an explicit --restore-path." >&2
		exit 64
	fi
	# The umask above only shapes a parent this run creates, and the default
	# container is a fixed name that outlives a run. One left at 0700 by an
	# earlier invocation would still block --chown's user, so set the mode rather
	# than inherit whatever created it. Root-owned per the check above, not a
	# symlink per the check before it, and dedicated to this script.
	if ! chmod 0711 "$restore_parent"; then
		echo "could not set the mode on restore parent '$restore_parent'; chmod's diagnostic is above." >&2
		exit 66
	fi
fi
if ! mkdir -p "$restore_path"; then
	echo "could not create restore path '$restore_path'; mkdir's diagnostic is above." >&2
	exit 66
fi
# Same gap the parent closes just above, for the leaf: its -L test sits before
# the whole parent guard, and mkdir -p is a silent no-op over a link to a
# directory. An explicit --restore-path may legitimately sit under a user-owned
# parent, so that user can plant the leaf as a symlink in the window and put
# duplicati, the lock, the marker, and both scoped passes on the far side.
if [[ -L $restore_path ]]; then
	echo "--restore-path must not be a symlink: $restore_path" >&2
	echo "  It was created or replaced while this run was starting." >&2
	exit 64
fi

# Taken before the restore marker, which must not include the wait.
lock_target

if [[ ! -r $db_path ]]; then
	echo "WARNING: local db at $db_path is missing or unreadable."
	echo "  duplicati-cli will trigger an implicit recreate, downloading every dindex."
	echo "  This can take hours on a multi-TiB archive at single-stream R2 throughput."
	echo "  Consider restoring the per-target SQLite from a sidecar copy first."
	echo
fi

# Marker plus pre-existing-directory inventory scope the post-restore chown
# and chmod to entries this restore writes. Restored files get a fresh ctime
# (newer than the marker's mtime); duplicati also bumps the ctime of
# pre-existing directories it writes into, so those are excluded through the
# inventory instead of being re-owned as a side effect.
#
# The marker lives inside --restore-path, not in $TMPDIR: -cnewer compares
# ctimes on the target filesystem against the marker's mtime, so a marker on a
# finer-grained filesystem (tmpfs nanoseconds vs. a 1s-granularity NFS or
# FAT-backed target) reads as newer than entries the restore just wrote and
# drops them from both the ownership pass and the final listing.
scope_dir=""
restore_marker=""
restore_lock=""
cleanup_scope() {
	[[ -n $scope_dir ]] && rm -rf "$scope_dir"
	[[ -n $restore_marker ]] && rm -f "$restore_marker" "${restore_marker}.probe"
	if [[ -n $restore_lock ]]; then
		local rmdir_err
		rmdir_err=$(rmdir "$restore_lock" 2>&1) || {
			echo "WARNING: could not remove the restore lock at '$restore_lock': ${rmdir_err}" >&2
			echo "  The next run against this path refuses with exit 64 until it is gone." >&2
		}
	fi
	return 0
}
trap cleanup_scope EXIT

# Two runs against one --restore-path scope against each other: each inventories
# pre_dirs over a tree the other is writing into, and each -cnewer window sweeps
# in the other's restored entries and applies its own --chown to them. That is
# this branch's own failure mode, between invocations instead of between the
# restore and pre-existing content. mkdir is atomic, so it settles the claim.
# Named under the marker prefix so the emptiness probe already ignores it and
# the orphan note above already covers clearing it after an untrappable death.
# Separate "already held" from "could not create at all": mkdir -p on an
# existing --restore-path is a no-op and succeeds on a read-only mount, so this
# is the first call that actually fails there. Discarding the errno would tell
# the operator to remove a lock that does not exist.
restore_lock_path="${restore_path}/.duplicati-restore-marker.lock"
lock_status=0
lock_err=$(mkdir "$restore_lock_path" 2>&1) || lock_status=$?
if [[ $lock_status -ne 0 ]]; then
	if [[ ! -d $restore_lock_path ]]; then
		echo "could not create the restore lock at '$restore_lock_path': ${lock_err}" >&2
		exit 66
	fi
	echo "refusing: a restore already holds '$restore_path'." >&2
	echo "  Concurrent runs scope against each other: each one's ctime window sweeps in" >&2
	echo "  the other's restored entries and applies its own --chown to them." >&2
	echo "  Remove ${restore_lock_path} if no restore is in flight." >&2
	exit 64
fi
restore_lock="$restore_lock_path"

# The emptiness probe ran before mkdir -p claimed the leaf, and the -L re-test
# covers only a symlink planted in that window. An explicit --restore-path may
# sit under a user-owned parent, so that user can instead create the leaf with
# content: the --force gate would be skipped and the root then chowned and
# chmod'd as though this run had created it. The lock makes the observation
# stable, so take it again now that it is held.
probe_restore_path
if [[ $restore_path_populated == true && $force != true ]]; then
	echo "refusing: --restore-path '$restore_path' became non-empty while this run was starting." >&2
	echo "  Re-run with --force to accept that, or pass a fresh directory." >&2
	exit 64
fi

# The chmod capability probe needs a private scratch directory, and it must run
# before the empty-root mode change so that change can use -h when available.
if ! scope_dir=$(mktemp -d -t duplicati-restore-scope.XXXXXX); then
	echo "could not create the scope directory; mktemp's diagnostic is above." >&2
	exit 66
fi

# chown -h is POSIX, but chmod grew -h/--no-dereference only in coreutils 9.5.
# Probe before the restore rather than discovering it afterwards: an unguarded
# `chmod -h` on an older build leaves the pre-restore root mode change and the
# permission pass following symlinks instead of skipping them. Degrade loudly
# instead of dropping the protection silently.
chmod_noderef=()
scope_probe="${scope_dir}/probe"
if ! : >"$scope_probe"; then
	echo "could not create the scope probe; shell's diagnostic is above." >&2
	exit 66
fi
chmod_probe_status=0
chmod_probe_err=$(chmod -h u+rw "$scope_probe" 2>&1) || chmod_probe_status=$?
if [[ $chmod_probe_status -eq 0 ]]; then
	chmod_noderef=(-h)
else
	echo "WARNING: chmod -h is unusable: ${chmod_probe_err}" >&2
	echo "  The pre-restore mode change on --restore-path and the permission pass will" >&2
	echo "  both follow a symlink swapped in for their operand instead of skipping it." >&2
	echo "  The chown pass is unaffected." >&2
fi

# mkdir -p is a no-op over an existing directory, so a leaf the operator
# pre-created under a default umask stands at 0755 until the permission pass
# runs after duplicati returns, exposing the restored names for the whole run.
# Narrow it now, matching what --help promises for a path this run creates or
# finds empty. A populated path keeps its own mode, per --force.
if [[ $restore_path_populated == false ]] && ! chmod "${chmod_noderef[@]}" 0700 "$restore_path"; then
	echo "could not set the mode on '$restore_path'; chmod's diagnostic is above." >&2
	exit 66
fi

if ! restore_marker=$(mktemp "${restore_path}/.duplicati-restore-marker.XXXXXX"); then
	echo "could not create the restore marker under '$restore_path'; mktemp's diagnostic is above." >&2
	exit 66
fi
pre_dirs="${scope_dir}/pre-dirs"

# -cnewer is strict, so an entry sharing the marker's timestamp tick is missed.
# Wait for the target's clock to move past the marker instead of backdating it:
# a backdated marker would sweep in pre-existing entries whose ctime landed in
# the window just before the restore, which is what this scoping exists to
# prevent.
marker_probe="${restore_marker}.probe"
marker_settled=false
for _ in {1..50}; do
	if ! rm -f "$marker_probe"; then
		echo "could not remove the previous restore marker probe under '$restore_path'; rm's diagnostic is above." >&2
		exit 66
	fi
	if ! (set -o noclobber && : >"$marker_probe"); then
		echo "could not create the restore marker probe under '$restore_path'; shell's diagnostic is above." >&2
		exit 66
	fi
	if [[ $marker_probe -nt $restore_marker ]]; then
		marker_settled=true
		break
	fi
	sleep 0.1
done
if ! rm -f "$marker_probe"; then
	echo "could not remove the restore marker probe under '$restore_path'; rm's diagnostic is above." >&2
	exit 66
fi
if [[ $marker_settled != true ]]; then
	echo "timestamps under '$restore_path' did not advance past the restore marker in 5s;" >&2
	echo "  cannot scope the post-restore chown/chmod to the entries this restore writes." >&2
	exit 66
fi

# Resolve --chown here too. The post-restore pass tolerates a per-entry failure
# because an entry can legitimately vanish under it, which makes an unresolvable
# user or group indistinguishable there: it fails on every entry and reads as a
# racy target. Catching it now costs one probe instead of a whole restore.
if [[ $chown_spec != "none" ]]; then
	chown_probe_status=0
	chown_probe_err=$(chown "$chown_spec" "$scope_probe" 2>&1) || chown_probe_status=$?
	if [[ $chown_probe_status -ne 0 ]]; then
		echo "--chown '${chown_spec}' cannot be applied: ${chown_probe_err}" >&2
		exit 64
	fi
fi
rm -f "$scope_probe"

# The pre-existing-directory inventory is the one scan that must not be
# tolerated: a short list makes comm -23 emit pre-existing directories as new,
# and the passes would then chown and chmod them, which is the regression this
# scoping removes. Fail before the restore starts, where nothing is lost yet,
# and say why rather than leaving find's bare exit 1 to be read as a duplicati
# failure.
if ! find "$restore_path" -mindepth 1 -type d -print0 | LC_ALL=C sort -z >"$pre_dirs"; then
	echo "could not inventory pre-existing directories under '$restore_path'." >&2
	echo "  A partial inventory would let the post-restore chown/chmod reach pre-existing" >&2
	echo "  directories, so refusing before the restore starts." >&2
	echo "  Quiesce other writers on the target and re-run." >&2
	exit 66
fi

# comm must collate identically to the sort feeding it: GNU comm compares with
# xmemcoll whenever LC_COLLATE is not C, so a C-sorted stream read under a
# UTF-8 locale pairs the streams wrongly (emitting pre-existing directories as
# new) and then exits non-zero on "input is not in sorted order", killing the
# script under pipefail after a successful restore.
restored_entries() {
	local rc=0
	find "$restore_path" -mindepth 1 -type f -cnewer "$restore_marker" -print0 || rc=$?
	find "$restore_path" -mindepth 1 -type d -cnewer "$restore_marker" -print0 |
		LC_ALL=C sort -z | LC_ALL=C comm -z -23 - "$pre_dirs" || rc=$?
	return "$rc"
}

declare -a restore_args=(
	"$dest"
	"--dbpath=${db_path}"
	"--restore-path=${restore_path}"
	"--include=[${user_regex}]"
	"--exclude=*"
	"--console-log-level=${log_level}"
	"--overwrite=${overwrite}"
	"--restore-volume-downloaders=8"
	"--restore-volume-decryptors=8"
	"--restore-volume-decompressors=8"
	"--restore-channel-buffer-size=32"
)
[[ -n $version_arg ]] && restore_args+=("--version=${version_arg}")
[[ -n $time_arg ]] && restore_args+=("--time=${time_arg}")
if [[ ${#extra_args[@]} -gt 0 ]]; then
	restore_args+=("${extra_args[@]}")
fi
if [[ ${#passthrough[@]} -gt 0 ]]; then
	restore_args+=("${passthrough[@]}")
fi

echo ">>> duplicati-cli restore ..."
start=$(date +%s)
set +e
duplicati-cli restore "${restore_args[@]}"
rc=$?
set -e
end=$(date +%s)
elapsed=$((end - start))

if [[ $rc -ne 0 ]]; then
	echo "duplicati-cli restore failed with exit code $rc after ${elapsed}s" >&2
	exit "$rc"
fi

# Walk the tree once and reuse the result: both passes below must act on the
# same set, and re-running the scans would traverse a populated --restore-path
# four more times and could pick up entries another writer added in between.
restored_list="${scope_dir}/restored"
restored_links="${scope_dir}/restored-links"
# A scan error must not abort the run: duplicati has already succeeded, and
# dying here would skip both passes and leave every restored file root-owned
# with the read-only modes they exist to repair. GNU find tolerates a plain
# file vanishing mid-walk but exits 1 when a directory disappears or turns
# unreadable, which a live --force target does on its own. A short list
# under-scopes the passes and is fixed by re-running; no pass at all is not.
scan_status=0
restored_entries >"$restored_list" || scan_status=$?
# Symlinks stay out of restored_entries because the chmod pass below follows
# them and would rewrite modes on targets outside the tree. Ownership still has
# to reach them: the replaced `chown -R` covered links, since GNU chown
# traverses with FTS_PHYSICAL and lchowns each one it meets. -h restores that
# without touching referents. Gated on the same condition as its only consumer:
# under --chown none this would otherwise walk the tree again for a list nobody
# reads, and an error during that walk would raise the incomplete-pass warning
# and exit 75 for a run that has no ownership pass to be incomplete.
if [[ $chown_spec != "none" ]]; then
	find "$restore_path" -mindepth 1 -type l -cnewer "$restore_marker" -print0 >"$restored_links" || scan_status=$?
fi

if [[ $scan_status -ne 0 ]]; then
	echo "WARNING: the post-restore scan exited ${scan_status}; find's own diagnostic is above." >&2
	echo "  A directory vanishing or turning unreadable mid-walk does this on a live target." >&2
	echo "  The passes below may cover fewer entries than the restore wrote." >&2
	echo "  Re-run once other writers are quiesced to finish them." >&2
fi

if [[ $chown_spec != "none" ]]; then
	echo
	echo "Applying chown ${chown_spec} to restored entries under ${restore_path}..."
	# -h on both: find classified these paths with -P at scan time, but chown
	# resolves each operand when it runs, so a writer in the tree could swap a
	# listed path for a symlink in between and have root re-own the referent
	# outside --restore-path. lchown(2) is identical to chown(2) for the regular
	# files and directories actually in the list, and the `chown -R` this replaced
	# was immune for the same reason (FTS_PHYSICAL, never dereferences).
	#
	# Tolerated for the same reason the scan is: the list is a snapshot, so an
	# entry can be unlinked before chown reaches it, and xargs turns that into
	# 123. Aborting here would skip the permission pass below and leave every
	# restored file with duplicati's cleared write bits. chown keeps going after a
	# failed operand, so the rest of the list is still applied. An unresolvable
	# --chown was already rejected before the restore, so it cannot land here.
	chown_status=0
	xargs -0 -r chown -h "$chown_spec" <"$restored_list" || chown_status=$?
	xargs -0 -r chown -h "$chown_spec" <"$restored_links" || chown_status=$?
	if [[ $restore_path_populated == false ]]; then
		chown -h "$chown_spec" "$restore_path" || chown_status=$?
	fi
	if [[ $chown_status -ne 0 ]]; then
		echo "WARNING: the chown pass exited ${chown_status}; an entry the scan listed may have" >&2
		echo "  vanished before chown reached it. The permission pass below still runs." >&2
	fi
fi

# Restore drops the owner write bit on dirs and files because duplicati's
# WriteMetadata applies CoreAttributes (FileAttributes.ReadOnly) unconditionally
# (FileRestoreDestinationProvider.cs), which on Linux translates to clearing
# the write bits. --restore-permissions=false does NOT suppress this; it only
# gates the unix-mode/uid/gid path. Re-grant owner rwX and strip group/other
# so the tree is usable post-chown without widening exposure. Scoped to the
# restored entries so pre-existing content keeps its modes.
# -h for the same reason as the chown pass: the list was classified at scan
# time, and chmod resolves each operand when it runs. GNU chmod skips a symlink
# operand under -h instead of reaching its referent, so a path swapped in the
# window is a no-op rather than a mode rewrite outside --restore-path.
# Tolerated like the chown pass, so a vanished entry cannot cost the root chmod
# below or the restored-files listing that follows it.
echo "Resetting permissions to u+rwX,go-rwx on restored entries under ${restore_path}..."
chmod_status=0
xargs -0 -r chmod "${chmod_noderef[@]}" u+rwX,go-rwx <"$restored_list" || chmod_status=$?
if [[ $restore_path_populated == false ]]; then
	chmod "${chmod_noderef[@]}" u+rwX,go-rwx "$restore_path" || chmod_status=$?
fi
if [[ $chmod_status -ne 0 ]]; then
	echo "WARNING: the permission pass exited ${chmod_status}; an entry the scan listed may have" >&2
	echo "  vanished before chmod reached it. Re-run once other writers are quiesced." >&2
fi

echo
echo "Files under ${restore_path} written during the restore window:"
if ! find "$restore_path" -type f -cnewer "$restore_marker" -printf '  %p (%s bytes)\n' | sort; then
	echo "WARNING: the listing walk failed; it may be shorter than what the restore wrote." >&2
fi

echo
printf 'Done in %ss.\n' "$elapsed"

# The scan and both passes fail open so a completed restore is never discarded,
# but a caller still has to be able to tell a fully applied run from one that
# only warned. 75 (EX_TEMPFAIL) carries exactly that: the restore succeeded,
# ownership and permissions are incomplete, re-run once writers are quiesced.
# chown_status is assigned only inside the chown branch, hence the default.
if [[ $scan_status -ne 0 || ${chown_status:-0} -ne 0 || $chmod_status -ne 0 ]]; then
	echo "the restore completed but the ownership/permission pass was incomplete." >&2
	exit 75
fi
