#!/usr/bin/env bash
# Build a tool that a binary cache normally serves, and print its store path.
# When a cache times out, Nix disables it for a minute and compiles what it
# would have served, which for the formatters takes longer than the job may. So
# stop a slow build and ask the cache again. The last attempt has no limit,
# because after a nixpkgs update the cache may really lack the tool.
set -euo pipefail

build=(nix build --accept-flake-config --no-link --print-out-paths "$1")
for attempt in 1 2; do
	status=0
	timeout 240 "${build[@]}" || status=$?
	# 124 is a timeout. Any other error would only come back.
	if [ "$status" -ne 124 ]; then
		exit "$status"
	fi
	echo "::warning::attempt $attempt to build $1 took over 4 minutes" >&2
	sleep 60
done
exec "${build[@]}"
