# shellcheck shell=bash
# Use this in .envrc: use flake_impure
# direnv goes on after a failed command, so a failure has to exit.
use_flake_impure() {
	local _flake_layout _flake_env
	watch_file flake.nix
	watch_file flake.lock
	_flake_layout=$(direnv_layout_dir) || exit
	# Nix does not create the profile's directory.
	mkdir -p "$_flake_layout" || exit
	_flake_env=$(nix print-dev-env --impure --profile "$_flake_layout/flake-profile") || exit
	eval "$_flake_env"
}
