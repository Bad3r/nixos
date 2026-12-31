# shellcheck shell=bash
# proton-drive.nix sets default_local_path, default_remote, default_direction,
# state_dir, rclone_config and extra.
# shellcheck disable=SC2154
local_path=${PROTON_DRIVE_LOCAL:-$default_local_path}
remote=${PROTON_DRIVE_REMOTE:-$default_remote}
direction=${PROTON_DRIVE_DIRECTION:-$default_direction}
state_key=$(printf '%s\0%s\0%s' "$direction" "$local_path" "$remote" | sha256sum | cut -c1-16)
marker="$state_dir/initialized-$state_key"
aborted="$state_dir/aborted-$state_key"

resync=0
force=0
bisync_force=()
for arg in "$@"; do
	case "$arg" in
	--resync) resync=1 ;;
	--force-resync)
		resync=1
		force=1
		;;
	--force) bisync_force=(--force) ;;
	*)
		echo "proton-drive-sync: unknown argument: $arg" >&2
		exit 2
		;;
	esac
done

case "$direction" in
bisync | up | down) ;;
*)
	echo "proton-drive-sync: unknown direction '$direction' (want bisync|up|down)" >&2
	exit 1
	;;
esac

if [ "${#bisync_force[@]}" -gt 0 ] && [ "$direction" != bisync ]; then
	echo "proton-drive-sync: --force is only valid for bisync; use --force-resync for one-way runs." >&2
	exit 2
fi

if [ "${#bisync_force[@]}" -gt 0 ]; then
	if [ ! -d "$local_path" ]; then
		echo "proton-drive-sync: '$local_path' does not exist; refusing --force because recreating it could delete the remote. Mount or populate it before retrying." >&2
		exit 1
	fi
	bisync_entries=$(find -H "$local_path" -mindepth 1 -maxdepth 1 -print -quit)
	if [ -z "$bisync_entries" ]; then
		echo "proton-drive-sync: '$local_path' is empty; refusing --force because it disables the bisync deletion guard. Confirm the local source is mounted and populated before retrying." >&2
		exit 1
	fi
fi

if [ "$direction" = "up" ] && [ ! -d "$local_path" ]; then
	echo "proton-drive-sync: '$local_path' does not exist; refusing to create it and mirror an empty local onto '$remote'." >&2
	exit 1
fi
mkdir -p "$state_dir" "$local_path"

# One run at a time. rclone's own lock is checked only after --resync has
# removed the marker, and it looks expired after a suspend. rclone inherits
# this lock, so it holds until rclone ends too.
exec 9>"$state_dir/lock"
if ! flock -n 9; then
	echo "proton-drive-sync: another run is still going; try again when it has finished." >&2
	exit 1
fi

# rclone reads RCLONE_<FLAG> for every registered flag before
# command-line parsing (fs/config/flags.go installFlag via
# fs.OptionToEnv), and the systemd user unit inherits the manager's
# environment, which the eval-time extraArgs assertion cannot see.
# Enumerating the dangerous names came up short twice: past the
# log-routing ones that move the record run_bisync greps for,
# RCLONE_FORCE skips both safety checks outright
# (cmd/bisync/operations.go guards each with `if !opt.Force`),
# RCLONE_RESYNC and RCLONE_RESYNC_MODE turn a normal fire into a
# superset merge (the latter also inverting the conflict winner the
# resync branch announces), RCLONE_DRY_RUN diverts the resync listings
# to `-dry` paths while that branch still writes $marker, leaving
# every later fire on a critical error the abort pattern never
# matches, and RCLONE_CONFLICT_LOSER=delete drops the losing copy of
# every conflict. Every flag this script depends on is passed
# explicitly and the command line wins, so clear the whole namespace.
# Prefix expansion, not compgen: nixpkgs' runtimeShell is built
# without progcomp, where compgen exits 127 and sweeps nothing.
for rclone_env_name in "${!RCLONE_@}"; do
	unset "$rclone_env_name"
done

common=(--config "$rclone_config" --protondrive-enable-caching=false --transfers=4 --checkers=8 --log-level INFO)
# The cap protects unattended timer runs. --resync lifts it for a
# confirmed one-way reconciliation unless the previous run aborted
# fatally; --force-resync is then required to bypass the latch.
delete_cap=(--max-delete=25)
if [ "$resync" -eq 1 ] && { [ "$force" -eq 1 ] || [ ! -e "$aborted" ]; }; then
	delete_cap=()
fi

sync_one_way() {
	local rc=0
	rclone sync "$@" || rc=$?
	if [ "$rc" -eq 7 ]; then
		# rclone can delete up to --max-delete files before returning
		# this fatal error. Clear the marker so the timer cannot repeat.
		rm -f -- "$marker"
		touch "$aborted"
		echo "proton-drive-sync: rclone aborted fatally (exit $rc); cleared the baseline so the timer stops. Verify '$local_path' and '$remote' are complete, then re-run 'proton-drive-sync --resync' with the cap or '--force-resync' to bypass it." >&2
	fi
	return "$rc"
}

run_bisync() {
	local rc=0
	local log
	log=$(mktemp -t proton-drive-sync-bisync.XXXXXX)
	# Ctrl-C and systemd signal tee too. It has to outlive rclone, which
	# otherwise dies on the closed pipe before it removes its lock file.
	rclone bisync "$@" 2>&1 | (trap '' HUP INT TERM && exec tee -- "$log" >&2) || rc=$?
	# rclone's bisync safety checks (excess deletes, all files changed)
	# set abort without critical, so no listing is invalidated and no
	# --resync lockout follows: the next timer fire would recompute the
	# same abort from a full uncached listing of both sides, forever.
	# Latch instead. The pattern is rclone's own ERROR record for
	# exactly the two checks whose documented release is --force
	# (cmd/bisync/{deltas,operations}.go); matching the bare phrase
	# would also latch on a transferred path that happens to contain it.
	if [ "$rc" -ne 0 ] &&
		grep -qE 'ERROR +: Safety abort: (too many deletes|all files were changed)' -- "$log"; then
		touch "$aborted"
		echo "proton-drive-sync: rclone's bisync safety check aborted the run without changing either side; latched the timer off. Confirm '$local_path' is mounted and its deletions are intended, then re-run 'proton-drive-sync --force'." >&2
	fi
	rm -f -- "$log"
	return "$rc"
}

# Without --max-lock, a lock that a crash or a power loss leaves behind stops
# every later run. rclone renews the lock of a run that is still going, and
# --recover lets the next one continue without a --resync.
bisync_common=(--workdir "$state_dir/bisync" --create-empty-src-dirs --resilient --recover --max-lock=2m)

case "$direction" in
up)
	# rclone sync mirrors local -> remote and deletes remote-only
	# files, so an unattended first run against a freshly created
	# empty local would wipe Proton. Gate the first run behind an
	# explicit --resync (after the operator confirms the local seed),
	# same as bisync; later timer runs proceed once the marker exists.
	if [ "$resync" -ne 1 ] && [ ! -e "$marker" ]; then
		echo "proton-drive-sync: no baseline; run 'proton-drive-sync --resync' once after confirming '$local_path' holds the desired seed (up mirrors local -> remote and deletes remote-only files)." >&2
		exit 1
	fi
	if [ "$force" -ne 1 ]; then
		local_entries=$(find -H "$local_path" -mindepth 1 -maxdepth 1 -print -quit)
		if [ -z "$local_entries" ]; then
			echo "proton-drive-sync: '$local_path' is empty; refusing to mirror an empty local onto '$remote' (unmounted or relocated data?). Re-run with --force-resync to confirm this is intentional." >&2
			exit 1
		fi
	fi
	sync_one_way "$local_path" "$remote" --create-empty-src-dirs "${delete_cap[@]}" "${common[@]}" "${extra[@]}"
	touch "$marker"
	rm -f -- "$aborted"
	;;
down)
	# rclone sync mirrors remote -> local and deletes local-only
	# files, so an unattended first run would clobber a local seed.
	# Same first-run gate as up/bisync.
	if [ "$resync" -ne 1 ] && [ ! -e "$marker" ]; then
		echo "proton-drive-sync: no baseline; run 'proton-drive-sync --resync' once after confirming '$remote' holds the desired contents (down mirrors remote -> local and deletes local-only files)." >&2
		exit 1
	fi
	if [ "$force" -ne 1 ]; then
		remote_entries=$(rclone lsf --max-depth=1 "$remote" "${common[@]}")
		if [ -z "$remote_entries" ]; then
			echo "proton-drive-sync: '$remote' is empty; refusing to mirror an empty remote onto '$local_path'. Re-run with --force-resync to confirm this is intentional." >&2
			exit 1
		fi
	fi
	sync_one_way "$remote" "$local_path" --create-empty-src-dirs "${delete_cap[@]}" "${common[@]}" "${extra[@]}"
	touch "$marker"
	rm -f -- "$aborted"
	;;
bisync)
	# Wait for rclone to finish when systemd stops the unit. Without the trap this
	# script ends first, and systemd then sends the signal that kills rclone.
	trap : TERM
	if [ "$resync" -eq 1 ]; then
		echo "proton-drive-sync: building bisync baseline (--resync; local side wins conflicts)" >&2
		# --recover would let the next run continue an interrupted resync from
		# the listings before it, and delete what it had not restored yet.
		rm -f -- "$marker"
		started="$state_dir/resync-started"
		touch "$started"
		rclone bisync "$local_path" "$remote" --resync "${bisync_common[@]}" "${bisync_force[@]}" "${common[@]}" "${extra[@]}" || {
			rc=$?
			echo "proton-drive-sync: the --resync did not finish; later runs refuse until 'proton-drive-sync --resync' completes." >&2
			exit "$rc"
		}
		# --recover goes back to the -old listings. rclone writes them at the
		# next sync only, and until then they are missing or older than the resync.
		# Other folder pairs keep their listings in the same directory: only take
		# the ones that this resync wrote.
		for listing in "$state_dir"/bisync/*.lst; do
			if [ "$listing" -nt "$started" ]; then
				cp -- "$listing" "$listing-old"
			fi
		done
		touch "$marker"
		rm -f -- "$aborted"
	elif [ ! -e "$marker" ]; then
		echo "proton-drive-sync: no bisync baseline; run 'proton-drive-sync --resync' once after confirming '$local_path' holds the desired seed contents." >&2
		exit 1
	elif [ -e "$aborted" ] && [ "${#bisync_force[@]}" -eq 0 ]; then
		# Clearing the marker would be the wrong stop: --resync merges
		# both sides into a superset, resurrecting the very deletions
		# that tripped the check instead of propagating them.
		echo "proton-drive-sync: the previous bisync hit rclone's safety check and changed nothing; refusing to repeat it every interval. Confirm '$local_path' is mounted and its deletions are intended, then re-run with --force to propagate them (or --resync to rebuild the baseline as a superset of both sides)." >&2
		exit 1
	else
		# rclone sync treats --max-delete as an absolute file count,
		# while bisync treats the same value as a percentage.
		run_bisync "$local_path" "$remote" "${bisync_common[@]}" --conflict-resolve=newer --max-delete=25 "${bisync_force[@]}" "${common[@]}" "${extra[@]}"
		rm -f -- "$aborted"
	fi
	;;
*)
	echo "proton-drive-sync: unknown direction '$direction' (want bisync|up|down)" >&2
	exit 1
	;;
esac
