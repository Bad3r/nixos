#!/usr/bin/env bash
# Build a tool that a binary cache normally serves, and print its store path.
# When a cache times out, Nix disables it for a minute and compiles what it
# would have served, which for the formatters takes longer than the job may. So
# stop a slow build and ask the cache again. The last attempt has no limit,
# because after a nixpkgs update the cache may really lack the tool.
set -euo pipefail

installable=$1
for attempt in 1 2; do
	if timeout 240 nix build --accept-flake-config --no-link \
		--print-out-paths "$installable"; then
		exit 0
	fi
	echo "::warning::attempt $attempt to build $installable failed or was slow" >&2
	sleep 60
done
exec nix build --accept-flake-config --no-link --print-out-paths "$installable"
