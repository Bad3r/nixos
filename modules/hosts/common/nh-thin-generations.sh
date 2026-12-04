# shellcheck shell=bash
# Thin a system profile to the first and last generation of each rolling
# 24 h window, so rollback points differ instead of repeating near-identical
# builds. Runs before `nh clean all`, which only knows an age cutoff and a
# newest-N floor.

usage() {
	cat <<'EOF'
Usage: nh-thin-generations [--dry-run] [--no-boot-update] [--windows N] [--floor N]
                           [--profile PATH] [--booted PATH] [--now EPOCH]

Keeps, per profile:
  - the generation the profile link selects and the booted one
  - the newest --floor generations by number (default 2)
  - the first and last generation of each 24 h window counted back from
    --now, for --windows windows (default 3)
Every other generation is deleted with nix-env --delete-generations, then the
boot menu is rewritten with switch-to-configuration boot so no entry points at
a deleted system. --no-boot-update skips that step.
EOF
}

profile=/nix/var/nix/profiles/system
booted=/run/booted-system
windows=3
floor=2
now=$(date +%s)
dry_run=0
boot_update=1

while (($#)); do
	case $1 in
	--profile)
		profile=$2
		shift 2
		;;
	--booted)
		booted=$2
		shift 2
		;;
	--windows)
		windows=$2
		shift 2
		;;
	--floor)
		floor=$2
		shift 2
		;;
	--now)
		now=$2
		shift 2
		;;
	--dry-run)
		dry_run=1
		shift
		;;
	--no-boot-update)
		boot_update=0
		shift
		;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		usage >&2
		exit 2
		;;
	esac
done

die() {
	echo "nh-thin-generations: $*" >&2
	exit 1
}

[[ -L $profile ]] || die "$profile is not a symlink"
dir=$(dirname -- "$profile")
name=$(basename -- "$profile")
pattern="^${name}-([0-9]+)-link\$"

selected_link=$(basename -- "$(readlink -- "$profile")")
[[ $selected_link =~ $pattern ]] || die "cannot parse generation from $profile -> $selected_link"
selected=${BASH_REMATCH[1]}

booted_target=
if [[ -e $booted ]]; then
	booted_target=$(readlink -f -- "$booted")
else
	echo "nh-thin-generations: $booted missing, no booted generation protected" >&2
fi

declare -A mtime target
numbers=()
shopt -s nullglob
for link in "$dir/$name"-*-link; do
	base=${link##*/}
	[[ $base =~ $pattern ]] || continue
	n=${BASH_REMATCH[1]}
	numbers+=("$n")
	mtime[$n]=$(stat -c %Y -- "$link")
	target[$n]=$(readlink -f -- "$link")
done
((${#numbers[@]} > 0)) || die "no generations under $dir"
mapfile -t numbers < <(printf '%s\n' "${numbers[@]}" | sort -n)
[[ -n ${mtime[$selected]:-} ]] || die "selected generation $selected has no link"

declare -A reason
mark() {
	reason[$1]="${reason[$1]:+${reason[$1]},}$2"
}

mark "$selected" selected

for n in "${numbers[@]}"; do
	if [[ -n $booted_target && ${target[$n]} == "$booted_target" ]]; then
		mark "$n" booted
	fi
done

for ((i = ${#numbers[@]} - 1; i >= 0 && i >= ${#numbers[@]} - floor; i--)); do
	mark "${numbers[i]}" newest
done

# Window by link mtime only; ranking inside a window is by generation number,
# because the host clock can run ahead until timesyncd steps it back.
declare -A first last
for n in "${numbers[@]}"; do
	age=$((now - mtime[$n]))
	if ((age < 0)); then age=0; fi
	w=$((age / 86400))
	if ((w < windows)); then
		if [[ -z ${first[$w]:-} ]]; then first[$w]=$n; fi
		last[$w]=$n
	fi
done
for ((w = 0; w < windows; w++)); do
	if [[ -n ${first[$w]:-} ]]; then
		mark "${first[$w]}" "window$w-first"
		mark "${last[$w]}" "window$w-last"
	fi
done

delete=()
for n in "${numbers[@]}"; do
	if [[ -n ${reason[$n]:-} ]]; then
		printf 'keep   %s  %s  %s\n' "$n" "$(date -d "@${mtime[$n]}" '+%F %T')" "${reason[$n]}"
	else
		printf 'delete %s  %s\n' "$n" "$(date -d "@${mtime[$n]}" '+%F %T')"
		delete+=("$n")
	fi
done

if ((${#delete[@]} == 0)); then
	echo "nothing to delete"
elif ((dry_run)); then
	echo "dry run: would delete ${#delete[@]} generations"
else
	nix-env --profile "$profile" --delete-generations "${delete[@]}"
	if ((boot_update)); then
		"$profile/bin/switch-to-configuration" boot
	fi
fi
