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

tmpdir=$(mktemp -d)
trap 'rm -r "$tmpdir"' EXIT
layout_dir="$tmpdir/layout dir"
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
# Loads the helper as an .envrc does, without errexit and with a line after it.
check_failure() {
	local name=$1 expected=$2 rc=0 output
	output=$(
		trap - EXIT
		set +e
		use_flake_impure
		printf 'went on, LOADED_FIXTURE=%s\n' "${LOADED_FIXTURE-unset}"
	) || rc=$?
	if [[ $rc != "$expected" || -n $output ]]; then
		printf 'failed %s: exit %s, output: %s\n' "$name" "$rc" "$output" >&2
		exit 1
	fi
}

layout_rc=23
nix_rc=0
check_failure direnv_layout_dir 23

layout_rc=0
nix_rc=19
check_failure print-dev-env 19

nix_rc=0
use_flake_impure
# shellcheck disable=SC2154 # set by eval inside use_flake_impure
[[ $LOADED_FIXTURE == 1 && $environment == staging ]]
printf 'direnv: failed and successful environment loads passed\n'
