# shellcheck shell=bash
# vault76: unlock, lock and auto-lock the LUKS2 volume vault76.
# vault76.nix sets VAULT76_UUID, VAULT76_DEFAULT_TIMEOUT (seconds),
# VAULT76_OWNER, the user whose desktop gets the auto-lock notifications, and
# VAULT76_MINUTE, the seconds in each minute of its timings, which the VM test
# shortens.

mnt=/srv/vault76
mapper=/dev/mapper/vault76
mount_unit=srv-vault76.mount
crypt_unit=systemd-cryptsetup@vault76.service
autolock_unit=vault76-autolock.service
state=/run/vault76
minute=$VAULT76_MINUTE
warn_s=$minute
poll_s=$((minute >= 6 ? minute / 6 : 1))

usage() {
	cat <<EOF
Usage: vault76 unlock [--timeout=DURATION]
       vault76 lock [--force]
       vault76 wipe [--force]
       vault76 status

unlock, lock and wipe run themselves through sudo when started as a user.

Commands:
  unlock    Unlock vault76 with a YubiKey or the passphrase and mount it at
            $mnt. On an unlocked vault76 it applies --timeout and restarts
            the idle clock.
  lock      Unmount and lock vault76. It refuses while a process uses it.
  wipe      Lock vault76, erase its key slots and zero-fill the partition.
            No YubiKey, passphrase or header backup opens its data again.
            It asks to type vault76 first.
  status    Show whether vault76 is unlocked, its timeout and its idle time.

Options:
  -t, --timeout=DURATION
            With unlock: lock after DURATION without a read or write on the
            drive: off, or minutes and hours such as 45m, 1h or 1h30m, at
            least 2m. A notification comes 1m before the lock and names the
            processes that use vault76; the lock unmounts vault76, then
            ends them with SIGTERM and SIGKILL 5s later.
            The value holds until the next lock; the default is $(fmt_duration "$VAULT76_DEFAULT_TIMEOUT").
  -f, --force
            With lock: end every process that uses vault76, with SIGTERM and
            SIGKILL 5s later, then lock it. Unsaved work in them is lost.
            With wipe: erase without asking.
  -h, --help
            Show this help.
EOF
}

die() {
	echo "vault76: $*" >&2
	exit 1
}

fmt_duration() {
	local s=$1 hour=$((60 * minute))
	if [[ $s == off ]]; then
		echo off
	elif ((s >= hour && s % hour == 0)); then
		echo "$((s / hour))h"
	elif ((s >= hour)); then
		echo "$((s / hour))h$((s % hour / minute))m"
	else
		echo "$((s / minute))m"
	fi
}

timeout_notice() {
	if [[ $1 == off ]]; then
		echo "Auto-lock is off."
	else
		echo "It locks after $(fmt_duration "$1") without a read or write."
	fi
}

# off, or the duration in seconds.
parse_timeout() {
	local v=$1 h=0 m=0
	if [[ $v == off ]]; then
		echo off
		return
	elif [[ $v =~ ^([0-9]{1,3})h(([0-9]{1,4})m)?$ ]]; then
		h=${BASH_REMATCH[1]}
		m=${BASH_REMATCH[3]:-0}
	elif [[ $v =~ ^([0-9]{1,5})m$ ]]; then
		m=${BASH_REMATCH[1]}
	else
		die "--timeout=$v: expected off or a duration such as 45m, 1h or 1h30m"
	fi
	local s=$(((10#$h * 60 + 10#$m) * minute))
	((s >= 2 * minute)) || die "--timeout=$v: the minimum is 2m, since the notification comes 1m before the lock"
	echo "$s"
}

# From /, so sudo holds no working directory on the volume. $0 is resolved
# first, since a relative one breaks after cd /.
need_root() {
	((EUID == 0)) || {
		local self
		self=$(readlink -f -- "$0")
		cd /
		exec sudo -- "$self" "${argv[@]}"
	}
}

current_timeout() {
	local t=""
	if [[ -r $state/timeout ]]; then
		read -r t <"$state/timeout" || true
	fi
	if [[ $t == off || $t =~ ^[0-9]+$ ]]; then
		echo "$t"
	else
		echo "$VAULT76_DEFAULT_TIMEOUT"
	fi
}

# unlock, lock and wipe hold this until they end. The auto-lock only tries
# it and skips its turn, so neither waits for the other.
take_lock() {
	install -d -m 0755 "$state"
	exec 9>"$state/lock"
	flock -w 120 9 || die "another vault76 unlock, lock or wipe is still running"
}

# Applies to the open session; the auto-lock reads it on every poll.
set_timeout() {
	install -d -m 0755 "$state"
	printf '%s\n' "$1" >"$state/timeout.new"
	mv "$state/timeout.new" "$state/timeout"
	touch "$state/reset"
}

clear_session_state() {
	rm -f "$state/timeout" "$state/reset" "$state/last-io" "$state/action"
}

# The processes holding files or a working directory on the volume. -M
# yields none when it is unmounted, instead of every process on root.
holder_pids() {
	fuser -M -m "$mnt" 2>/dev/null || true
}

# Named by argv[0]: a process systemd starts keeps the start of the command's
# full path as its comm, and coreutils tools share one executable.
holders() {
	local pid name
	for pid in "$@"; do
		name=$(tr '\0' '\n' <"/proc/$pid/cmdline" 2>/dev/null | head -n 1) || true
		[[ -n $name ]] || name=$(cat "/proc/$pid/comm" 2>/dev/null) || continue
		printf '%7s %s\n' "$pid" "${name##*/}"
	done
}

# The holders' distinct names on one line, escaped for notification markup.
holder_names() {
	local pids
	read -ra pids <<<"$(holder_pids)"
	holders "${pids[@]}" | awk '{print $2}' | sort -u | paste -sd' ' | sed 's/&/\&amp;/g; s/</\&lt;/g'
}

# 0: locked. 2: in use, the holders on stdout. 1: a step failed.
lock_volume() {
	if mountpoint -q "$mnt"; then
		local busy pids
		read -ra pids <<<"$(holder_pids)"
		busy=$(holders "${pids[@]}") || true
		if [[ -n $busy ]]; then
			echo "$busy"
			return 2
		fi
		systemctl stop "$mount_unit" || return 1
	fi
	systemctl stop "$crypt_unit" || return 1
	# After a failed close the unit is already stopped, and its stop closes nothing.
	if [[ -e $mapper ]] && cryptsetup close vault76; then
		systemctl reset-failed "$crypt_unit" || echo "vault76: resetting $crypt_unit failed" >&2
	fi
	if [[ -e $mapper ]]; then
		echo "vault76: $mapper is still open after $crypt_unit stopped" >&2
		return 1
	fi
	clear_session_state
}

# SIGTERM to every holder, then SIGKILL to those left after 5 s. A holder
# that outlives both, such as one stuck in the kernel, makes lock_volume
# refuse. A file of this process's own on the volume, such as a redirected
# stdout, makes it refuse too, so then it ends nothing. Under lock --force,
# the invoking shell and sudo may be holders: ignoring SIGTERM and SIGHUP
# keeps this process alive when sudo relays its SIGTERM or the terminal goes.
# The auto-lock runs it in a subshell. $1 names the function that lists the
# holders, holder_pids by default.
evict_holders() {
	local list=${1:-holder_pids} sig i busy pid pids
	cd /
	for pid in $("$list"); do
		[[ $pid != "$$" ]] || return 0
	done
	trap '' TERM HUP
	for sig in TERM KILL; do
		read -ra pids <<<"$("$list")"
		((${#pids[@]} > 0)) || return 0
		busy=$(holders "${pids[@]}")
		printf 'vault76: sending SIG%s to these processes on %s:\n%s\n' "$sig" "$mnt" "$busy" >&2
		# A holder that exited after the listing makes kill fail for its pid alone.
		kill -s "$sig" "${pids[@]}" 2>/dev/null || true
		for ((i = 0; i < 50; i++)); do
			[[ -n $("$list") ]] || return 0
			sleep 0.1
		done
	done
}

# Once the volume is detached, its path leads to the empty mount point, while
# the device still matches every file, working directory and mapping on it.
device_holder_pids() {
	fuser -m "$mapper" 2>/dev/null || true
}

# The auto-lock's lock of a volume in use. Detaching first leaves a holder
# that restarts only the empty, immutable mount point. The holders still
# inside are ended, and the mapping closes once nothing holds it.
# The mount unit stays masked until vault76 unlock: a restarted unit with a
# path on the volume can neither mount it again meanwhile nor ask for a
# YubiKey afterwards.
# 0: locked. 1: a step failed; after the detach, the volume stays open.
detach_volume() {
	local i open=""
	systemctl mask --runtime --quiet "$mount_unit" || return 1
	if ! umount --lazy "$mnt"; then
		systemctl unmask --runtime --quiet "$mount_unit" || echo "vault76: unmasking $mount_unit failed" >&2
		return 1
	fi
	evict_holders device_holder_pids
	# The last holder's exit unmounts XFS. The drive saw no write for the whole timeout, so little is left to write back.
	for ((i = 0; i < 150; i++)); do
		[[ -e $mapper ]] || break
		open=$(dmsetup info -c --noheadings -o open vault76 2>/dev/null) || open=""
		[[ ${open// /} != 0 ]] || break
		sleep 0.2
	done
	if [[ -e $mapper && ${open// /} != 0 ]]; then
		echo "vault76: $mapper is still open 30 s after its holders were ended" >&2
		return 1
	fi
	systemctl stop "$crypt_unit" || return 1
	[[ ! -e $mapper ]] || return 1
	clear_session_state
}

unlock() {
	local timeout=$1
	[[ -e /dev/disk/by-uuid/$VAULT76_UUID ]] || die "the vault76 drive (LUKS UUID $VAULT76_UUID) is not attached"
	take_lock
	# Masked by an auto-lock that ended processes.
	if [[ $(systemctl is-enabled "$mount_unit" 2>/dev/null || true) == masked-runtime ]]; then
		systemctl unmask --runtime --quiet "$mount_unit"
	fi
	if mountpoint -q "$mnt"; then
		echo "vault76 is already unlocked at $mnt"
		[[ -n $timeout ]] || touch "$state/reset"
	else
		systemctl start "$mount_unit" || die "unlock failed; see: journalctl -b -u $crypt_unit -u $mount_unit"
		rm -f "$state/timeout"
	fi
	[[ -z $timeout ]] || set_timeout "$timeout"
	systemctl start "$autolock_unit"
	status
}

lock() {
	local force=$1 out rc=0
	((force == 0)) || ! mountpoint -q "$mnt" || evict_holders
	out=$(lock_volume) || rc=$?
	case $rc in
	0)
		systemctl stop "$autolock_unit"
		echo "vault76 is locked"
		;;
	2)
		printf 'vault76 stays unlocked: these processes use %s:\n%s\n' "$mnt" "$out" >&2
		exit 1
		;;
	*) die "lock failed; see: systemctl status $mount_unit $crypt_unit" ;;
	esac
}

status() {
	if mountpoint -q "$mnt"; then
		local timeout last=""
		timeout=$(current_timeout)
		echo "vault76 is unlocked at $mnt"
		if [[ $timeout == off ]]; then
			echo "auto-lock: off until the next lock"
		else
			echo "auto-lock: after $(fmt_duration "$timeout") without a read or write"
		fi
		if [[ -e $state/reset ]]; then
			echo "idle: 0m"
		else
			if [[ -r $state/last-io ]]; then
				read -r last <"$state/last-io" || true
			fi
			if [[ $last =~ ^[0-9]+$ ]]; then
				echo "idle: $(fmt_duration $(((EPOCHSECONDS - last) / minute * minute)))"
			fi
		fi
		systemctl is-active --quiet "$autolock_unit" || echo "warning: $autolock_unit is not running, so nothing locks vault76 on idle"
	elif [[ -e $mapper ]]; then
		echo "vault76 is unlocked but not mounted; lock it with: vault76 lock"
	else
		echo "vault76 is locked"
	fi
}

# The key slots in a LUKS2 header.
keyslot_count() {
	cryptsetup luksDump "$1" | awk '/^Keyslots:/ { k = 1; next } /^[A-Z][a-z]+:/ { k = 0 } k && /^ +[0-9]+: / { n++ } END { print n + 0 }'
}

# A header backup restores erased key slots, so the encrypted data goes too.
# Zero-fill (BLKZEROOUT) reads back as zeros on any drive; a plain discard
# guarantees that only where the drive promises it.
wipe() {
	local force=$1 dev answer slots
	dev=$(readlink -f "/dev/disk/by-uuid/$VAULT76_UUID") && [[ -b $dev ]] ||
		die "the vault76 drive (LUKS UUID $VAULT76_UUID) is not attached"
	cryptsetup isLuks "$dev" || die "$dev holds no LUKS header"
	slots=$(keyslot_count "$dev")
	if ((force == 0)); then
		[[ -t 0 ]] || die "wipe asks for confirmation on a terminal; pass --force to skip it"
		cat >&2 <<EOF
This erases vault76 on $dev ($(lsblk -dno SIZE "$dev" | tr -d ' ')): its $slots key slots, then every
block of the partition. No YubiKey, passphrase or header backup opens it again.
EOF
		read -r -p "Type vault76 to erase it: " answer || answer=""
		[[ $answer == vault76 ]] || die "not confirmed; nothing was erased"
	fi
	take_lock
	lock 0
	echo "erasing $slots key slots of $dev"
	cryptsetup luksErase -q "$dev" || die "luksErase failed; the key slots may be intact"
	slots=$(keyslot_count "$dev")
	((slots == 0)) || die "luksErase finished, but $slots key slots remain"
	echo "zero-filling $dev"
	blkdiscard -f -z "$dev" ||
		die "the key slots are erased, but zero-filling $dev failed: a header backup still opens its data"
	echo "vault76 is erased: no key slot is left and $dev reads as zeros."
	echo "Destroy every header backup too, and remove vault76.nix from the configuration."
}

# Read and write completions of the dm device; page-cache hits never reach it.
io_counters() {
	local dm r w
	dm=$(basename "$(readlink -f "$mapper")")
	read -r r _ _ _ w _ <"/sys/block/$dm/stat" || return 1
	echo "$r $w"
}

# Fills notify_argv with the command that reaches the owner's desktop.
notify_cmd() {
	local uid gid bus
	if ! uid=$(id -u "$VAULT76_OWNER" 2>/dev/null) || ! gid=$(id -g "$VAULT76_OWNER" 2>/dev/null); then
		echo "no user $VAULT76_OWNER; notification not shown" >&2
		return 1
	fi
	bus=/run/user/$uid/bus
	[[ -S $bus ]] || {
		echo "no session bus for $VAULT76_OWNER; notification not shown" >&2
		return 1
	}
	notify_argv=(env "DBUS_SESSION_BUS_ADDRESS=unix:path=$bus" setpriv "--reuid=$uid" "--regid=$gid" --init-groups --
		notify-send -a vault76 -h string:x-dunst-stack-tag:vault76 -h string:x-canonical-private-synchronous:vault76)
}

# urgency, summary, body; replaces the previous vault76 notification.
notify() {
	echo "$2: $3" >&2
	local notify_argv
	notify_cmd || return 0
	"${notify_argv[@]}" -u "$1" -- "$2" "$3" || echo "notify-send failed" >&2
}

autolock() {
	install -d -m 0755 "$state"
	# Drop any action file left behind by a killed daemon before the poll loop reads it.
	rm -f "$state/action"
	local last_io=$EPOCHSECONDS prev="" cur timeout idle warned_at=0 warn_pid=0 wait_pid=0 failed_noted=0 rewarned=0 ending warned_names="" names=() name body last_poll=$EPOCHSECONDS rc action
	kill_warning() {
		if ((warn_pid > 0)); then
			kill "$warn_pid" 2>/dev/null || true
			wait "$warn_pid" 2>/dev/null || true
		fi
		warn_pid=0
		rm -f "$state/action"
	}
	stop_warning() {
		kill_warning
		warned_at=0
	}
	# notify-send's exit leaves a critical warning on screen; replace it.
	retract_warning() {
		if ((wait_pid > 0)); then
			kill "$wait_pid" 2>/dev/null || true
			wait "$wait_pid" 2>/dev/null || true
			wait_pid=0
		fi
		((warned_at > 0)) || {
			stop_warning
			return 0
		}
		stop_warning
		if [[ -e $mapper ]]; then
			notify normal "vault76 stays unlocked" "Its auto-lock stopped."
		else
			notify normal "vault76 locked" "It was locked while the warning was out."
		fi
	}
	# A read or write, the Keep unlocked action, or vault76 unlock restarts the clock.
	restart_clock() {
		last_io=$EPOCHSECONDS
		failed_noted=0
		rewarned=0
		if ((warned_at > 0)); then
			stop_warning
			notify normal "vault76 stays unlocked" "$1"
		fi
	}
	trap 'retract_warning; exit 0' TERM INT
	while mountpoint -q "$mnt"; do
		timeout=$(current_timeout)
		if cur=$(io_counters) && [[ $cur != "$prev" ]]; then
			[[ -z $prev ]] || restart_clock "The drive was read or written."
			prev=$cur
		fi
		if [[ -e $state/reset ]]; then
			rm -f "$state/reset"
			restart_clock "$(timeout_notice "$timeout")"
		fi
		# Empty while the warning waits for an answer.
		action=""
		if [[ -r $state/action ]]; then
			read -r action <"$state/action" || true
		fi
		if [[ $action == default ]]; then
			rm -f "$state/action"
			restart_clock "$(timeout_notice "$timeout")"
		fi
		# A suspend past the warning minute gives a fresh warning before holders end.
		if ((warned_at > 0 && EPOCHSECONDS - last_poll > warn_s)); then
			stop_warning
		fi
		last_poll=$EPOCHSECONDS
		printf '%s\n' "$last_io" >"$state/last-io.new"
		mv "$state/last-io.new" "$state/last-io"
		if [[ $timeout == off ]]; then
			((warned_at == 0)) || stop_warning
		else
			idle=$((EPOCHSECONDS - last_io))
			if ((warned_at == 0 && idle >= timeout - warn_s)); then
				warned_at=$EPOCHSECONDS
				echo "idle for $(fmt_duration "$idle"): warning before the lock" >&2
				body="No read or write for $(fmt_duration "$idle"). Middle-click this notification, or use the drive, to keep it unlocked."
				ending=$(holder_names)
				warned_names=$ending
				[[ -z $ending ]] || body+=" Locking ends: $ending."
				local notify_argv
				if notify_cmd; then
					rm -f "$state/action"
					# exec keeps notify-send's pid in warn_pid; it waits for the action.
					(exec "${notify_argv[@]}" -u critical -A "default=Keep unlocked" -- "vault76 locks in 1 minute" "$body" \
						>"$state/action") &
					warn_pid=$!
				fi
			fi
			# The lock waits a full minute after the warning, also after a suspend.
			if ((warned_at > 0 && idle >= timeout && EPOCHSECONDS - warned_at >= warn_s)); then
				rc=0
				ending=$(holder_names)
				read -ra names <<<"$ending"
				for name in "${names[@]}"; do
					# A holder the warning did not name gets one more warning per idle period.
					((rewarned == 1)) || [[ " $warned_names " == *" $name "* ]] || rc=unwarned
				done
				[[ $rc == unwarned ]] || (
					exec 9>"$state/lock"
					flock -n 9 || exit 3
					if [[ -n $(holder_pids) ]]; then
						# A clock restart since this poll began spares the holders; the next poll applies it.
						[[ ! -e $state/reset && $(cat "$state/action" 2>/dev/null) != default && $(io_counters) == "$prev" ]] || exit 3
						detach_volume
						exit $?
					fi
					lock_volume >/dev/null
				) || rc=$?
				case $rc in
				0)
					stop_warning
					body="No read or write for $(fmt_duration "$idle")."
					[[ -z $ending ]] || body+=" It ended: $ending."
					notify normal "vault76 locked" "$body"
					exit 0
					;;
				# A holder came after the check; the next poll ends it.
				2) ;;
				# A vault76 command is running; it decides.
				3) ;;
				unwarned)
					rewarned=1
					stop_warning
					;;
				# Detached but still open: the loop ends, and its close attempt reports.
				*)
					if mountpoint -q "$mnt" && ((failed_noted == 0)); then
						failed_noted=1
						notify critical "vault76 failed to lock" "It retries every $poll_s s. See: systemctl status $mount_unit $crypt_unit"
					fi
					;;
				esac
			fi
		fi
		sleep "$poll_s" &
		wait $! || true
	done
	kill_warning
	# Unmounted but still open, as after a failed mount or a stop of the mount
	# alone. Exit 3: nothing is left open (or remounted). Exit 4: a vault76
	# command holds the lock.
	rc=0
	(
		exec 9>"$state/lock"
		flock -n 9 || exit 4
		mountpoint -q "$mnt" && exit 3
		clear_session_state
		[[ -e $mapper ]] || exit 3
		systemctl stop "$crypt_unit" || true
		[[ ! -e $mapper ]]
	) || rc=$?
	case $rc in
	0)
		warned_at=0
		notify normal "vault76 locked" "It was unmounted."
		;;
	3) retract_warning ;;
	4)
		if ((warned_at > 0)); then
			# Wait interruptibly so SIGTERM or lock release settles $mapper before retracting.
			(
				exec 9>"$state/lock"
				flock -w 120 9
			) &
			wait_pid=$!
			wait "$wait_pid" || true
			wait_pid=0
			retract_warning
		fi
		;;
	*)
		warned_at=0
		notify critical "vault76 failed to lock" "It is unmounted, but $mapper is still open. See: systemctl status $crypt_unit"
		;;
	esac
}

argv=("$@")
opts=$(getopt -o t:fh -l timeout:,force,help -n vault76 -- "$@") || {
	usage >&2
	exit 2
}
eval set -- "$opts"
timeout="" force=0
while true; do
	case $1 in
	-t | --timeout)
		timeout=$(parse_timeout "$2") || exit 1
		shift
		;;
	-f | --force) force=1 ;;
	-h | --help)
		usage
		exit 0
		;;
	--)
		shift
		break
		;;
	esac
	shift
done
if (($# == 0)); then
	usage >&2
	exit 2
fi
cmd=$1
shift
(($# == 0)) || die "unexpected argument: $1"
[[ -z $timeout || $cmd == unlock ]] || die "--timeout goes with unlock"
((force == 0)) || [[ $cmd == lock || $cmd == wipe ]] || die "--force goes with lock or wipe"
case $cmd in
unlock)
	need_root
	unlock "$timeout"
	;;
lock)
	need_root
	take_lock
	lock "$force"
	;;
wipe)
	need_root
	wipe "$force"
	;;
status) status ;;
help) usage ;;
# The loop vault76-autolock.service runs.
autolock-daemon)
	need_root
	autolock
	;;
*)
	echo "vault76: unknown command: $cmd" >&2
	usage >&2
	exit 2
	;;
esac
