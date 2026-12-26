#!/usr/bin/env bash
set -euo pipefail
export DRY_RUN=true LC_ALL=C
sut=${GENERATION_MANAGER:-generation-manager}

for count in --help two 1.5 -1 0 '' 999999999999999999999999; do
	rc=0
	output=$("$sut" rollback "$count" 2>&1) || rc=$?
	if [[ $rc == 0 || $output == *'Would execute:'* ]]; then
		steps=$(grep -c 'Would execute:' <<<"$output" || true)
		printf 'rollback %s: exit %s, %s rollback commands planned\n' "$count" "$rc" "$steps" >&2
		exit 1
	fi
done
output=$("$sut" rollback)
[[ $(grep -Fc 'Would execute: sudo nixos-rebuild switch --rollback' <<<"$output") == 1 ]]
for count in 1 2 08; do
	output=$("$sut" rollback "$count")
	[[ $(grep -Fc 'Would execute: sudo nixos-rebuild switch --rollback' <<<"$output") == "$((10#$count))" ]]
done
printf 'generation-manager: rollback counts passed\n'
