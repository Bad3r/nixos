# shellcheck shell=bash
# direnv goes on after a failed command, so a failure has to exit.

# Enhanced 'layout' function for common project types
layout_poetry() {
	if [[ ! -f pyproject.toml ]]; then
		# shellcheck disable=SC2016
		log_error 'No pyproject.toml found. Use `poetry new` or `poetry init` to create one first.'
		exit 2
	fi

	local VENV
	VENV=$(poetry env info --path 2>/dev/null) || true

	if [[ -z $VENV || ! -d $VENV/bin ]]; then
		log_status "No virtual environment exists. Executing \`poetry install\` to create one."
		poetry install || exit
		VENV=$(poetry env info --path) || exit
	fi

	export VIRTUAL_ENV=$VENV
	export POETRY_ACTIVE=1
	PATH_add "$VENV/bin"
}

# Use this in .envrc: use flake_impure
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
