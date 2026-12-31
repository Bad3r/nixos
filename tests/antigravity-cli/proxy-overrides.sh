# shellcheck shell=bash
# modules/agents/antigravity-cli/checks.nix sets the paths of what this tests.
# shellcheck disable=SC2030,SC2031,SC2154
set -euo pipefail
cd "$TMPDIR"
fail() {
	echo "FAIL: $*" >&2; exit 1
}

# Standalone templates keep their exact local bytes after composition.
(cd "$templates_source" && find . -type f -name '*.tmpl' -print0) | while IFS= read -r -d "" name; do
	cmp "$templates_source/$name" "$default_templates/$name" || fail "rendered standalone template differs: $name"
done

check_runtime_path() {
	# shellcheck source=/dev/null
	. "$wrapper_env"
	[ "$TEMPLATE_DATA_DIR" = "$1" ] || fail "unexpected runtime directory: $TEMPLATE_DATA_DIR"
}
(
	unset TEMPLATE_DATA_DIR
	check_runtime_path '/local/flat templates'
)
TEMPLATE_DATA_DIR='/caller override' check_runtime_path '/caller override'

# 2. Offline unit tests of _proxy_overrides.py (pin parsing, flags, guidelines drift & rewrite)
# and DevModeOverrides.response() blocking on fake flows.
cp "$proxy_addon" proxy_overrides.py
cp "$guidelines_pin" server-guidelines.sha256
python3 -I "$proxy_overrides_test"

# allow_hosts matches only Google API endpoints rewritten by the addon.
for host in daily-cloudcode-pa.googleapis.com:443 cloudcode-pa.googleapis.com:443 \
	aicode.googleapis.com:443 daily-cloudcode-pa.googleapis.com; do
	grep -qP -- "$allow_hosts" <<<"$host" || fail "allow_hosts missed $host"
done
for host in api.github.com:443 oauth2.googleapis.com:443 evil-cloudcode-pa.googleapis.com:443 \
	daily-cloudcode-pa.googleapis.com.evil.com:443; do
	! grep -qP -- "$allow_hosts" <<<"$host" || fail "allow_hosts matched $host"
done

# 3. Real mitmdump startup via mkProxyStartScript: sd_notify READY=1, bundle.pem, SPKI match openssl,
# and typed flag overrides that survive escapeShellArg and --set.
export XDG_STATE_HOME="$TMPDIR/state"
state_dir="$XDG_STATE_HOME/antigravity-proxy"
ln -s "$proxy_start" proxy-start
python3 -I "$proxy_startup_test"

expected_spki=$(openssl x509 -in "$state_dir/ca/mitmproxy-ca-cert.pem" -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64)
actual_spki=$(tr -d '[:space:]' <"$state_dir/spki.txt")
[ "$actual_spki" = "$expected_spki" ] || fail "SPKI mismatch: got '$actual_spki', expected '$expected_spki'"
[ "$(stat -c %a "$state_dir/bundle.pem")" = "600" ] || fail "bundle.pem permissions"
[ "$(stat -c %a "$state_dir/spki.txt")" = "600" ] || fail "spki.txt permissions"
grep -Fq -- "$(sed -n '2p' "$state_dir/ca/mitmproxy-ca-cert.pem")" "$state_dir/bundle.pem" || fail "bundle.pem missing proxy CA"

# 4. agy wrapper fails closed when CA artifacts are missing, but utility subcommands still run.
empty_state="$TMPDIR/empty-state"
if XDG_STATE_HOME="$empty_state" "$wrapped_agy" -p hi >/dev/null 2>"$TMPDIR/missing.err"; then
	fail "agy -p succeeded without proxy CA artifacts"
fi
grep -q 'antigravity-proxy CA artifacts missing' "$TMPDIR/missing.err" || fail "missing CA error text"
XDG_STATE_HOME="$empty_state" "$wrapped_agy" --help | grep '^ARGS:--help$' || fail "agy --help blocked without proxy"
XDG_STATE_HOME="$empty_state" "$wrapped_agy" plugin install foo | grep '^ARGS:plugin install foo$' || fail "agy plugin blocked without proxy"
XDG_STATE_HOME="$empty_state" "$wrapped_agy" agentapi status | grep '^ARGS:agentapi status$' || fail "agy agentapi blocked without proxy"

# 5. agy wrapper exports TEMPLATE_DATA_DIR + proxy env, and _shell.nix restores original env for child commands.
cli_out=$(
	unset HTTPS_PROXY HTTP_PROXY https_proxy http_proxy NO_PROXY no_proxy NODE_EXTRA_CA_CERTS TEMPLATE_DATA_DIR
	export SSL_CERT_FILE=/etc/ssl/certs/orig-ca.crt
	export XDG_STATE_HOME="$TMPDIR/state"
	export RUN_NESTED_BASH=1
	"$wrapped_agy" -p hi
)
printf '%s\n' "$cli_out" | grep -Fq "TEMPLATE_DATA_DIR=$default_templates" || fail "missing TEMPLATE_DATA_DIR: $cli_out"
printf '%s\n' "$cli_out" | grep -Fq "HTTPS_PROXY=http://127.0.0.1:18099" || fail "missing HTTPS_PROXY: $cli_out"
printf '%s\n' "$cli_out" | grep -Fq "SSL_CERT_FILE=$state_dir/bundle.pem" || fail "missing SSL_CERT_FILE: $cli_out"
printf '%s\n' "$cli_out" | grep -Fq "NODE_EXTRA_CA_CERTS=$state_dir/ca/mitmproxy-ca-cert.pem" || fail "missing NODE_EXTRA_CA_CERTS: $cli_out"
printf '%s\n' "$cli_out" | grep -Fq "CHILD:HTTPS_PROXY=UNSET SSL_CERT_FILE=/etc/ssl/certs/orig-ca.crt ACTIVE=UNSET ORIG=UNSET PIN=UNSET" ||
	fail "child shell did not restore pre-proxy env: $cli_out"

# 6. Hub wrapper fails closed without spki.txt, prepends Electron flags, and language_server restores pinned env.
if XDG_STATE_HOME="$empty_state" "$hub_wrapper" --foo >/dev/null 2>&1; then
	fail "hub wrapper succeeded without proxy CA artifacts"
fi
hub_out=$(
	unset HTTPS_PROXY HTTP_PROXY https_proxy http_proxy NO_PROXY no_proxy NODE_EXTRA_CA_CERTS TEMPLATE_DATA_DIR
	export XDG_STATE_HOME="$TMPDIR/state"
	"$hub_wrapper" --foo
)
printf '%s\n' "$hub_out" | grep -Fq "HUB_ARGS:--proxy-server=http://127.0.0.1:18099 --ignore-certificate-errors-spki-list=$expected_spki --foo" ||
	fail "hub args mismatch: $hub_out"
printf '%s\n' "$hub_out" | grep -Fq "LS_RESTORED_TPL=$default_templates" || fail "LS did not restore TEMPLATE_DATA_DIR: $hub_out"
printf '%s\n' "$hub_out" | grep -Fq "LS_RESTORED_SSL=$state_dir/bundle.pem" || fail "LS did not restore SSL_CERT_FILE: $hub_out"
printf '%s\n' "$hub_out" | grep -Fq "LS_RESTORED_PIN=UNSET" || fail "LS leaked ANTIGRAVITY_PIN_SSL_CERT_FILE: $hub_out"

echo "ok: antigravity-cli proxy overrides and wrappers" >"$out"
