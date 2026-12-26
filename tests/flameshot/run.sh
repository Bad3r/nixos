#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
pictures="/fixture/Family's Photos"
if command -v flameshot-screenshot-dir-fragment >/dev/null 2>&1; then
	fragment=$(flameshot-screenshot-dir-fragment)
else
	fragment=$(nix-instantiate --eval --strict --json "$script_dir/screenshot-dir.nix" --argstr pictures "$pictures" | jq -r .)
fi
called=0
mkdir() {
	called=1
	[[ $# == 2 && $1 == -p && $2 == "$pictures/screenshots" ]]
}
eval "$fragment"
[[ $called == 1 ]]
printf 'flameshot: screenshot directory passed as one exact argument\n'
