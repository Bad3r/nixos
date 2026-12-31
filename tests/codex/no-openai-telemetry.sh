# shellcheck shell=bash
# modules/agents/codex/checks.nix sets codex_version, src, statsig_key, endpoint_pattern
# and endpoint_files.
# shellcheck disable=SC2154
failed=0
fail() {
	echo "FAIL (codex $codex_version): $1" >&2
	failed=1
}
grep -qF '(analytics_enabled != Some(false)).then(' "$src"/analytics/src/client.rs ||
	fail "analytics/src/client.rs no longer gates analytics events on analytics.enabled"
statsig=$(tr -s ' \n' ' ' <"$src"/core/src/statsig.rs || true)
[ -n "$statsig" ] || fail "core/src/statsig.rs is missing or empty; find what now gates the Statsig client"
grep -qF -- "$statsig_key" <<<"$statsig" ||
	fail "core/src/statsig.rs changed statsig_key; recheck what keeps the Statsig client from starting, then update statsigKey"
found=$(cd "$src" && grep -rlE --include='*.rs' "$endpoint_pattern" . |
	sed 's|^\./||' | grep -vE '(^|/)tests?(/|\.rs$)|_tests?\.rs$' | LC_ALL=C sort || true)
[ "$found" = "$endpoint_files" ] ||
	fail "the files naming OpenAI telemetry endpoints changed; audit what each sends and which setting stops it, then update endpointFiles. Found: $(tr "\n" " " <<<"$found")"
[ "$failed" = 0 ]
touch "$out"
