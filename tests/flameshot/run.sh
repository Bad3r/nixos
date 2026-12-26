#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

pictures="/fixture/Family's Photos"
# The package of the check, which writes the module's activation script.
fragment=$(flameshot-screenshot-dir-fragment)
called=0
mkdir() {
	called=1
	[[ $# == 2 && $1 == -p && $2 == "$pictures/screenshots" ]]
}
# Home Manager only prints the command in a dry run.
ran=0
run() {
	ran=1
	"$@"
}
eval "$fragment"
[[ $ran == 1 && $called == 1 ]]
printf 'flameshot: screenshot directory passed as one exact argument\n'
