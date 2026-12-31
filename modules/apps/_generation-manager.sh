# shellcheck shell=bash
set -euo pipefail
export LC_ALL=C

# Dry run support
DRY_RUN="${DRY_RUN:-false}"
case "$DRY_RUN" in
true | false) ;;
*)
	echo "Error: DRY_RUN must be true or false: $DRY_RUN" >&2
	exit 1
	;;
esac

PROFILE=/nix/var/nix/profiles/system

# Color codes for output
RED=$'\033[0;31m'
GREEN=$'\033[0;32m'
YELLOW=$'\033[1;33m'
BLUE=$'\033[0;34m'
NC=$'\033[0m' # No Color

execute_cmd() {
	if [ "$DRY_RUN" = "true" ]; then
		printf "%b[DRY RUN]%b Would execute:" "$YELLOW" "$NC"
		printf " %q" "$@"
		printf "\n"
	else
		"$@"
	fi
}

# Any garbage collection, also one that min-free starts, deletes the
# store paths of deleted generations, so drop their boot entries.
refresh_boot_menu() {
	execute_cmd sudo "$PROFILE/bin/switch-to-configuration" boot
}

print_help() {
	cat <<HELP
${BLUE}Generation Manager - NixOS generation management tool${NC}

Usage: generation-manager <command> [args]

Commands:
  ${GREEN}list${NC}              List all system generations
  ${GREEN}clean [N]${NC}         Delete all but the current generation, the N-1 before it
                    and any newer ones (default: 5)
  ${GREEN}switch <host>${NC}     Switch to configuration for host
  ${GREEN}rollback [N]${NC}      Rollback N generations (default: 1)
  ${GREEN}diff <g1> <g2>${NC}    Compare two generations
  ${GREEN}current${NC}           Show current generation info
  ${GREEN}gc${NC}                Delete store paths no generation uses
  ${GREEN}info <gen>${NC}        Show detailed info about a generation

Environment:
  ${YELLOW}DRY_RUN=true${NC}      Show what would be done without doing it
HELP
}

case "${1:-help}" in
list)
	echo -e "${BLUE}System generations:${NC}"
	# Listing takes the profile lock, which only root can open.
	sudo nix-env --list-generations -p "$PROFILE"
	;;

current)
	echo -e "${BLUE}Current generation:${NC}"
	current_path=$(readlink "$PROFILE")
	current_gen="${current_path%-link}"
	current_gen="${current_gen##*-}"
	echo "Generation: $current_gen"
	echo "Profile: $current_path"
	echo "Date: $(stat -c %y "$(dirname "$PROFILE")/$current_path" | cut -d' ' -f1,2)"
	;;

info)
	if [ -z "${2:-}" ]; then
		echo -e "${RED}Error: Generation number required${NC}" >&2
		exit 1
	fi
	gen_path="$PROFILE-$2-link"
	if [ ! -e "$gen_path" ]; then
		echo -e "${RED}Error: Generation $2 does not exist${NC}" >&2
		exit 1
	fi
	echo -e "${BLUE}Generation $2 Information:${NC}"
	echo "Path: $gen_path"
	echo "Date: $(stat -c %y "$gen_path" | cut -d' ' -f1,2)"
	echo "Kernel: $(basename "$gen_path"/kernel-modules/lib/modules/*)"
	echo "NixOS Version: $(cat "$gen_path/nixos-version" 2>/dev/null || echo "Unknown")"
	;;

clean)
	keep="${2:-5}"
	echo -e "${YELLOW}Keeping $keep generations up to the current one, and any newer ones...${NC}"
	execute_cmd sudo nix-env --delete-generations "+$keep" -p "$PROFILE"
	refresh_boot_menu
	;;

gc)
	echo -e "${YELLOW}Running garbage collection...${NC}"
	refresh_boot_menu
	execute_cmd sudo nix-collect-garbage
	;;

switch)
	if [ -z "${2:-}" ]; then
		echo -e "${RED}Error: Host name required${NC}" >&2
		exit 1
	fi
	echo -e "${YELLOW}Switching to configuration for host: $2${NC}"
	execute_cmd sudo nixos-rebuild switch --flake ".#$2"
	;;

rollback)
	gens="${2-1}"
	if [[ ! $gens =~ ^[0-9]+$ ]] || ! [ "$gens" -gt 0 ] 2>/dev/null; then
		echo "Error: rollback count must be a positive integer: $gens" >&2
		exit 1
	fi
	gens=$((10#$gens))
	current=$(readlink "$PROFILE")
	current=${current%-link}
	current=${current##*-}
	mapfile -t older < <(
		for link in "$PROFILE"-*-link; do
			number=${link%-link}
			number=${number##*-}
			if [[ $number =~ ^[0-9]+$ ]] && ((number < current)); then echo "$number"; fi
		done | sort -rn
	)
	if ((gens > ${#older[@]})); then
		echo "Error: only ${#older[@]} generation(s) are older than the current one" >&2
		exit 1
	fi
	echo -e "${YELLOW}Rolling back $gens generation(s)...${NC}"
	# nixos-rebuild --rollback goes only one back, and first tries to build itself,
	# which fails without a nixos-config.
	execute_cmd sudo nix-env --switch-generation "${older[gens - 1]}" -p "$PROFILE"
	# As nixos-rebuild does, in a unit of its own that writes to the journal, so
	# that it survives the terminal.
	execute_cmd sudo systemd-run --collect --no-ask-password --quiet --wait --verbose --output=cat \
		--service-type=exec --unit=nixos-rebuild-switch-to-configuration \
		"$PROFILE/bin/switch-to-configuration" switch
	;;

diff)
	if [ -z "${2:-}" ] || [ -z "${3:-}" ]; then
		echo -e "${RED}Usage: generation-manager diff <gen1> <gen2>${NC}" >&2
		exit 1
	fi
	gen1="$PROFILE-$2-link"
	gen2="$PROFILE-$3-link"

	if [ ! -e "$gen1" ]; then
		echo -e "${RED}Error: Generation $2 does not exist${NC}" >&2
		exit 1
	fi
	if [ ! -e "$gen2" ]; then
		echo -e "${RED}Error: Generation $3 does not exist${NC}" >&2
		exit 1
	fi

	echo -e "${BLUE}Comparing generation $2 with $3:${NC}"
	if command -v nix-diff >/dev/null 2>&1; then
		nix-diff "$gen1" "$gen2"
	else
		echo -e "${YELLOW}nix-diff not installed, showing basic diff...${NC}"
		diff -u <(nix-store -qR "$gen1" | sort) <(nix-store -qR "$gen2" | sort) || true
	fi
	;;

help | --help | -h)
	print_help
	;;

*)
	echo -e "${RED}Unknown command: $1${NC}" >&2
	print_help >&2
	exit 1
	;;
esac
