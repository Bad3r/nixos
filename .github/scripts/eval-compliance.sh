#!/usr/bin/env bash
# Evaluate check groups of .github/check-compliance.nix in parallel, one process
# each, and merge their plans. Every group runs to its end, so that one run
# reports the errors of all of them.
set -euo pipefail

if [ "$#" -lt 2 ]; then
	echo "usage: eval-compliance.sh <output.json> <group>..." >&2
	exit 2
fi
output=$1
shift

plan=$(<.github/check-compliance.nix)
parts=$(mktemp -d)
pids=()
for group in "$@"; do
	# "path:." avoids fetching the private secrets submodule.
	{
		start=$SECONDS
		status=0
		nix eval --accept-flake-config --no-eval-cache --json "path:.#checks.x86_64-linux" \
			--apply "($plan) \"$group\"" >"$parts/$group.json" || status=$?
		echo "finished after $((SECONDS - start)) s with exit code $status"
		exit "$status"
	} 2>&1 | sed -u "s|^|[$group] |" &
	pids+=("$!")
done

failed=()
for index in "${!pids[@]}"; do
	wait "${pids[$index]}" || failed+=("${*:index+1:1}")
done
if [ "${#failed[@]}" -gt 0 ]; then
	echo "::error::evaluation failed in: ${failed[*]}"
	exit 1
fi

jq -s 'reduce .[] as $part ({}; . * $part)' "$parts"/*.json >"$output"
