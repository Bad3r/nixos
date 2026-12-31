# shellcheck shell=bash
# playwright.nix sets playwright_bin, browser_executable, use_dedicated_profile and profile_directory.
# shellcheck disable=SC2154
set -euo pipefail

command_name=""
if [ "$#" -gt 0 ]; then
	command_name="$1"
	shift
fi

args=("$@")
extra_args=()

has_flag() {
	local flag="$1"
	for arg in "${args[@]}"; do
		# A short flag's value may follow directly, as in -bfirefox.
		if [[ "$arg" == "$flag" || "$arg" == "$flag="* || ("$flag" == -? && "$arg" == "$flag"*) ]]; then
			return 0
		fi
	done
	return 1
}

case "$command_name" in
open | codegen)
	# Playwright would use this path and profile for any browser, so a call
	# that names one goes without them. --device names one too.
	if ! has_flag "--browser" && ! has_flag "-b" && ! has_flag "--channel" && ! has_flag "--device"; then
		extra_args+=("--browser=chromium")
		export PWTEST_CLI_EXECUTABLE_PATH="$browser_executable"

		if [ "$use_dedicated_profile" = true ]; then
			# Playwright ignores --load-storage when it has a profile.
			if ! has_flag "--user-data-dir" && ! has_flag "--load-storage"; then
				profile_dir="${XDG_CACHE_HOME:-$HOME/.cache}/$profile_directory"
				mkdir -p "$profile_dir"
				# Playwright keeps the lock until it exits.
				exec 9<"$profile_dir"
				if flock -n 9; then
					extra_args+=("--user-data-dir=$profile_dir")
				else
					echo "playwright: the profile is in use, so this session starts with an empty one" >&2
				fi
			fi
		fi
	fi
	;;
esac

if [ -n "$command_name" ]; then
	exec "$playwright_bin" "$command_name" "${extra_args[@]}" "${args[@]}"
fi

exec "$playwright_bin" "${args[@]}"
