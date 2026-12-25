#!/usr/bin/env bash
# drop-nix-token - remove the access-tokens entry that install-nix records.
#
# Usage: drop-nix-token.sh [<nix-configuration-directory> [<receipt>]]

set -euo pipefail

conf=${1:-/etc/nix}
receipt=${2:-/nix/receipt.json}

mapfile -t tokens < <(
	sudo grep -rhs access-tokens "$conf" | grep -oE 'github\.com=[^[:space:]]+' |
		cut -d= -f2- | sort -u
)
if [ "${#tokens[@]}" -eq 0 ]; then
	echo "::error::no access-tokens entry in $conf; install-nix changed"
	exit 1
fi

sudo find "$conf" -type f -exec sed -i '/access-tokens/d' {} +
# The receipt holds the installer's whole configuration, and only an uninstall
# reads it.
if [ -e "$receipt" ]; then
	sudo chmod 0600 "$receipt"
fi

for token in "${tokens[@]}"; do
	if grep -rqsF -- "$token" "$conf" "$receipt"; then
		echo "::error::a file still holds the Nix token"
		exit 1
	fi
done
echo "removed the token from $conf"
