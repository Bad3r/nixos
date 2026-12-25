#!/usr/bin/env bash
# drop-nix-token - remove the access-tokens entry that install-nix records.
#
# Usage: sudo drop-nix-token.sh [<nix-configuration-directory> [<receipt>]]
#
# The whole script runs as root, because sudo logs the arguments of each command
# it starts and the runner user can read that log.

set -euo pipefail

conf=${1:-/etc/nix}
receipt=${2:-/nix/receipt.json}

mapfile -t tokens < <(
	grep -rhs access-tokens "$conf" | grep -oE 'github\.com=[^[:space:]]+' |
		cut -d= -f2- | sort -u
)
if [ "${#tokens[@]}" -eq 0 ]; then
	echo "::error::no access-tokens entry in $conf; install-nix changed"
	exit 1
fi

find "$conf" -type f -exec sed -i '/access-tokens/d' {} +

for token in "${tokens[@]}"; do
	# The receipt records the configuration that the installer was given.
	if [ -e "$receipt" ]; then
		sed -i "s|$token|removed|g" "$receipt"
	fi
	files=("$conf")
	if [ -e "$receipt" ]; then files+=("$receipt"); fi
	# 1 is "no match"; 2 is a file that grep could not read.
	status=0
	grep -rqF -- "$token" "${files[@]}" || status=$?
	if [ "$status" -ne 1 ]; then
		echo "::error::the Nix token may still be in ${files[*]}"
		exit 1
	fi
done
echo "removed the token from $conf"
