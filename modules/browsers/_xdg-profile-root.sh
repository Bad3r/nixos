# shellcheck shell=bash
# Part of the Home Manager activation script, which sets DRY_RUN_CMD and uses set -eu.
# _gecko-mk-profile.nix sets browser_name, xdg_root, legacy_root and coreutils.
# shellcheck disable=SC2154

move_aside() {
	stamp="$("$coreutils/date" +%Y%m%dT%H%M%S)"
	backup="$xdg_root.$stamp.hm.bk"
	n=0
	while [ -e "$backup" ] || [ -L "$backup" ]; do
		n=$((n + 1))
		backup="$xdg_root.$stamp-$n.hm.bk"
	done
	echo "$browser_name XDG profile root $xdg_root: $1; moving it to $backup" >&2
	# -T keeps mv from descending into a backup that already exists.
	$DRY_RUN_CMD "$coreutils/mv" -T "$xdg_root" "$backup"
}

if [ -L "$xdg_root" ]; then
	xdg_resolved="$("$coreutils/readlink" -m "$xdg_root")"
	legacy_resolved="$("$coreutils/readlink" -m "$legacy_root")"

	if [ "$xdg_resolved" != "$legacy_resolved" ]; then
		move_aside "symlink resolves to $xdg_resolved, expected $legacy_resolved"
	fi
elif [ -e "$xdg_root" ]; then
	reason="expected a symlink to $legacy_root"
	# The rename keeps open descriptors valid, so a browser holding this
	# path keeps writing into the backup while every later launch follows
	# the new symlink to $legacy_root. Gecko unlinks <profile>/lock on a
	# clean exit but not after SIGKILL, so a stale one outlives a dead
	# process: report it, never gate the move on it.
	for lock in "$xdg_root"/*/lock; do
		[ -L "$lock" ] || continue
		reason="$reason ($browser_name may still be running against $lock; restart it, then look for anything it wrote after this point in the backup)"
		break
	done
	move_aside "$reason"
fi
