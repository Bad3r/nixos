# shellcheck shell=bash
# proton-drive-check.nix sets the paths, sync and the lists of flags.
# shellcheck disable=SC2154
set -o errexit -o nounset -o pipefail

# Every path below is a fixed /tmp path, so without the sandbox's
# private /tmp another user could plant the root and have the
# mkdir and seed-file writes below follow its symlinks. mkdir
# fails on an existing directory or symlink, which also catches
# leftover state from an earlier unsandboxed run.
if ! mkdir -m 700 -- "$check_root" 2>/dev/null; then
	echo "apps/rclone-proton-drive-sync: $check_root already exists; this check needs the sandbox's private /tmp" >&2
	exit 1
fi
trap 'rm -rf -- "$check_root"' EXIT

export HOME="$check_root/home"
mkdir -p "$local_path"
: >"$local_path/seed"
PROTON_DRIVE_STUB_CALLS="$TMPDIR/rclone-calls"
export PROTON_DRIVE_STUB_CALLS
: >"$PROTON_DRIVE_STUB_CALLS"

fail() {
	echo "apps/rclone-proton-drive-sync: $1" >&2
	exit 1
}
marker_count() { find "$state" -maxdepth 1 -name "$1" | wc -l; }
call_count() { wc -l <"$PROTON_DRIVE_STUB_CALLS"; }

PROTON_DRIVE_STUB_EXIT=0 "$sync" --resync
[ "$(marker_count 'initialized-*')" -eq 1 ] || fail "--resync must write the baseline marker"
[ "$(marker_count 'aborted-*')" -eq 0 ] || fail "--resync must not latch"

# rclone's bisync safety checks set abort without critical, so
# they leave the listings valid and exit non-zero having changed
# nothing. Without the latch the timer recomputes this abort from
# a full listing of both sides every interval, forever.
#
# The RCLONE_ variables here are the payload for the script's
# namespace sweep, and the stub exits 99 on any survivor. They
# deliberately reach past the log-routing and safety-disabling
# names two earlier rounds enumerated: RCLONE_DRY_RUN,
# RCLONE_RESYNC_MODE and RCLONE_CONFLICT_LOSER are equally
# destructive and were never on any list, which is why the guard
# is a namespace and not a list.
rc=0
PROTON_DRIVE_STUB_EXIT=2 \
	RCLONE_LOG_FILE=/dev/null RCLONE_SYSLOG=true RCLONE_USE_JSON_LOG=true \
	RCLONE_LOG_LEVEL=NOTICE RCLONE_LOG_FORMAT=nolevel RCLONE_LOG_SYSTEMD=true \
	RCLONE_FORCE=true RCLONE_RESYNC=true \
	RCLONE_DRY_RUN=true RCLONE_RESYNC_MODE=path2 RCLONE_CONFLICT_LOSER=delete \
	PROTON_DRIVE_STUB_STDERR='ERROR : Safety abort: too many deletes (>25%, 8 of 8) on Path1 "/x". Run with --force if desired.' \
	"$sync" || rc=$?
[ "$rc" -ne 0 ] || fail "a bisync safety abort must fail the run"
[ "$(marker_count 'aborted-*')" -eq 1 ] || fail "a bisync safety abort must latch the tuple"
[ "$(marker_count 'initialized-*')" -eq 1 ] || fail "a bisync safety abort must keep the baseline marker"

before=$(call_count)
rc=0
PROTON_DRIVE_STUB_EXIT=0 "$sync" || rc=$?
[ "$rc" -eq 1 ] || fail "a latched tuple must exit 1"
[ "$(call_count)" -eq "$before" ] || fail "a latched tuple must not reach rclone"

PROTON_DRIVE_STUB_EXIT=0 "$sync" --force
[ "$(marker_count 'aborted-*')" -eq 0 ] || fail "--force must release the latch"
grep -q -- '--force' "$PROTON_DRIVE_STUB_CALLS" || fail "--force must reach rclone"

# rejectedFlags refuses these in extraArgs on the premise that
# the module passes its own value and an extraArg would replace
# it. Deleting one from the invocation leaves that guard
# forbidding an override of a flag that is no longer there, and
# every other case here green. This is the first run that
# reaches rclone by the normal bisync path.
last_call=$(tail -n1 "$PROTON_DRIVE_STUB_CALLS")
for flag in "${owned[@]}"; do
	case "$last_call" in
	*"$flag"*) ;;
	*) fail "a normal bisync run must pass $flag" ;;
	esac
done

# A transient backend failure must keep retrying on the timer;
# latching it would strand the sync until a human runs --force.
rc=0
PROTON_DRIVE_STUB_EXIT=5 \
	PROTON_DRIVE_STUB_STDERR='ERROR : Attempt 1/3 failed: connection reset by peer' \
	"$sync" || rc=$?
[ "$rc" -ne 0 ] || fail "a transient rclone failure must fail the run"
[ "$(marker_count 'aborted-*')" -eq 0 ] || fail "a transient rclone failure must not latch"

# An INFO line echoes the transferred path, so the abort text can
# reach the log without either safety check having fired.
rc=0
PROTON_DRIVE_STUB_EXIT=5 \
	PROTON_DRIVE_STUB_STDERR='2026/01/01 00:00:00 INFO  : notes/Safety abort: too many deletes.md: Copied (new)' \
	"$sync" || rc=$?
[ "$rc" -ne 0 ] || fail "the stubbed failure must fail the run"
[ "$(marker_count 'aborted-*')" -eq 0 ] || fail "a transferred path naming the abort must not latch"

# The second safety check rclone releases with --force.
rc=0
PROTON_DRIVE_STUB_EXIT=2 \
	PROTON_DRIVE_STUB_STDERR='2026/01/01 00:00:00 ERROR : Safety abort: all files were changed on Path1 "/x". Run with --force if desired.' \
	"$sync" || rc=$?
[ "$rc" -ne 0 ] || fail "an all-files-changed abort must fail the run"
[ "$(marker_count 'aborted-*')" -eq 1 ] || fail "an all-files-changed abort must latch the tuple"

# The other release the refusal message advertises, on a
# different branch than --force.
PROTON_DRIVE_STUB_EXIT=0 "$sync" --resync
[ "$(marker_count 'aborted-*')" -eq 0 ] || fail "--resync must release the latch"
[ "$(marker_count 'initialized-*')" -eq 1 ] || fail "--resync must keep the baseline marker"

# Every case above runs the default bisync direction, so
# sync_one_way, which is where the one-way branches clear the
# baseline and latch on rclone's exit 7, had never executed.
# The direction is part of the tuple key, so these markers are
# the up tuple's own and the bisync ones stay put.
PROTON_DRIVE_DIRECTION=up PROTON_DRIVE_STUB_EXIT=0 "$sync" --resync
[ "$(marker_count 'initialized-*')" -eq 2 ] ||
	fail "up --resync must write its own baseline marker"

rc=0
PROTON_DRIVE_DIRECTION=up PROTON_DRIVE_STUB_EXIT=7 "$sync" || rc=$?
[ "$rc" -eq 7 ] || fail "a fatal one-way abort must propagate rclone's exit 7"
[ "$(marker_count 'initialized-*')" -eq 1 ] ||
	fail "a fatal one-way abort must clear its own baseline marker"
[ "$(marker_count 'aborted-*')" -eq 1 ] || fail "a fatal one-way abort must latch the tuple"

# The latch withholds the cap-free --resync that would otherwise
# follow a fatal abort; only --force-resync bypasses it.
rc=0
PROTON_DRIVE_DIRECTION=up PROTON_DRIVE_STUB_EXIT=0 "$sync" --resync || rc=$?
[ "$rc" -eq 0 ] || fail "up --resync after a fatal abort must succeed (exit $rc)"
case "$(tail -n1 "$PROTON_DRIVE_STUB_CALLS")" in
*--max-delete=25*) ;;
*) fail "--resync after a fatal one-way abort must retain the deletion cap" ;;
esac

# That --resync succeeded, so sync_one_way cleared $aborted. The
# cap-free assertion below would then be satisfied by the
# "[ ! -e $aborted ]" disjunct rather than by force, leaving
# --force-resync's documented purpose unpinned. Re-latch first,
# so only [ "$force" -eq 1 ] can drop the cap.
rc=0
PROTON_DRIVE_DIRECTION=up PROTON_DRIVE_STUB_EXIT=7 "$sync" || rc=$?
[ "$rc" -eq 7 ] || fail "re-latching the up tuple must propagate rclone's exit 7"
[ "$(marker_count 'aborted-*')" -eq 1 ] || fail "re-latching the up tuple must latch"

PROTON_DRIVE_DIRECTION=up PROTON_DRIVE_STUB_EXIT=0 "$sync" --force-resync
case "$(tail -n1 "$PROTON_DRIVE_STUB_CALLS")" in
*--max-delete*) fail "--force-resync must bypass the deletion cap" ;;
*) ;;
esac
[ "$(marker_count 'aborted-*')" -eq 0 ] || fail "--force-resync must release the latch"

# down mirrors remote -> local and deletes local-only files, so
# the emptiness probe is what stops a listing that came back
# empty from wiping the local tree. It was the one direction
# with no coverage, and the only one whose deletions are local.
# --force-resync skips both the first-run gate and the probe;
# the fire after it hits the probe against a remote the stub
# reports as empty, which is the refusal.
PROTON_DRIVE_DIRECTION=down PROTON_DRIVE_STUB_EXIT=0 "$sync" --force-resync
[ "$(marker_count 'initialized-*')" -eq 3 ] ||
	fail "down --force-resync must write its own baseline marker"

rc=0
PROTON_DRIVE_DIRECTION=down PROTON_DRIVE_STUB_EXIT=0 "$sync" || rc=$?
[ "$rc" -eq 1 ] ||
	fail "an empty remote listing must refuse to mirror onto the local tree"
[ "$(marker_count 'initialized-*')" -eq 3 ] ||
	fail "a refused down run must leave every baseline marker in place"

# A --resync during another run must not cost that run's baseline.
rc=0
calls=$(call_count)
flock "$state/lock" "$sync" --resync || rc=$?
[ "$rc" -eq 1 ] || fail "a second run must refuse while another one holds the lock"
[ "$(call_count)" -eq "$calls" ] || fail "a second run must not start rclone"
[ "$(marker_count 'initialized-*')" -eq 3 ] || fail "a refused --resync must leave every baseline marker in place"

# An interrupted --resync leaves the listings from before it, and a later run
# would delete what the resync had not restored yet.
mkdir -p "$state/bisync"
echo new >"$state/bisync/x.lst"
echo old >"$state/bisync/x.lst-old"
echo new >"$state/bisync/other.lst"
echo old >"$state/bisync/other.lst-old"
# The stub writes no listings: a time in the future stands for one that this
# resync wrote, one in the past for the listing of another folder pair.
touch -d '+1 hour' "$state/bisync/x.lst"
touch -d '-1 hour' "$state/bisync/other.lst"
rc=0
PROTON_DRIVE_STUB_EXIT=5 "$sync" --resync || rc=$?
[ "$rc" -eq 5 ] || fail "an interrupted --resync must fail the run"
[ "$(marker_count 'initialized-*')" -eq 2 ] || fail "an interrupted --resync must clear the baseline marker"
grep -qxF old "$state/bisync/x.lst-old" || fail "an interrupted --resync must not replace the backup listings"
PROTON_DRIVE_STUB_EXIT=0 "$sync" --resync
[ "$(marker_count 'initialized-*')" -eq 3 ] || fail "a completed --resync must write the marker again"
grep -qxF new "$state/bisync/x.lst-old" || fail "a completed --resync must replace the backup listings"
grep -qxF old "$state/bisync/other.lst-old" || fail "a --resync must not replace the backup listings of another folder pair"

# Every flag any invocation above actually passed must be one
# extraArgs cannot replace, or one deliberately left tunable.
# Reading the recorded argv rather than a hand-kept list is what
# makes this cover a flag missing from both: that is how
# --create-empty-src-dirs sat outside them while four rounds
# patched the flags beside it.
while read -r flag; do
	case " $rejected $tunable " in
	*" $flag "*) ;;
	*) fail "the script passes $flag, which extraArgs can replace and neither list covers" ;;
	esac
done < <(grep -oh -- '--[a-z][a-z0-9-]*' "$PROTON_DRIVE_STUB_CALLS" | sort -u)

touch "$out"
