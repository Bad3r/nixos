#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
if command -v direnv-stdlib-fixture >/dev/null 2>&1; then
	stdlib=$(direnv-stdlib-fixture)
else
	stdlib=$(nix-instantiate --eval --strict --json "$script_dir/stdlib.nix" | jq -r .)
fi
eval "$stdlib"

layout_dir="$(mktemp -d)/layout dir"
watch_file() { :; }
direnv_layout_dir() {
	printf '%s\n' "$layout_dir"
	return "$layout_rc"
}
nix() {
	[[ $# == 4 && $1 == print-dev-env && $2 == --impure && $3 == --profile && $4 == "$layout_dir/flake-profile" && -d $layout_dir ]] || return 77
	printf 'export LOADED_FIXTURE=1 environment=staging\n'
	return "$nix_rc"
}

unset LOADED_FIXTURE environment
layout_rc=23
nix_rc=0
rc=0
use_flake_impure || rc=$?
if [[ $rc != "$layout_rc" || -v LOADED_FIXTURE || -v environment ]]; then
	printf 'failed direnv_layout_dir: helper exit %s, LOADED_FIXTURE=%s, environment=%s\n' \
		"$rc" "${LOADED_FIXTURE-unset}" "${environment-unset}" >&2
	exit 1
fi

layout_rc=0
nix_rc=19
rc=0
use_flake_impure || rc=$?
if [[ $rc != "$nix_rc" || -v LOADED_FIXTURE || -v environment ]]; then
	printf 'failed print-dev-env: helper exit %s, LOADED_FIXTURE=%s, environment=%s\n' \
		"$rc" "${LOADED_FIXTURE-unset}" "${environment-unset}" >&2
	exit 1
fi

nix_rc=0
use_flake_impure
# shellcheck disable=SC2154 # set by eval inside use_flake_impure
[[ $LOADED_FIXTURE == 1 && $environment == staging ]]
printf 'direnv: failed and successful environment loads passed\n'
