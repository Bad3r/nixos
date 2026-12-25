#!/usr/bin/env bash
# shellcheck shell=bash
# Runs the packaged dnsleak against stubbed resolvectl and curl. Each stub
# prints a file from DNSLEAK_STUBS and fails when that file is missing.
set -euo pipefail
export LC_ALL=C

if ! SUT="${DNSLEAK:-$(command -v dnsleak)}"; then
	printf 'run.sh: dnsleak is not on PATH; build the script-tests check or set DNSLEAK\n' >&2
	exit 2
fi

DNSLEAK_STUBS="$(mktemp -d)"
export DNSLEAK_STUBS
trap 'rm -r "${DNSLEAK_STUBS}"' EXIT

tests_passed=0

# scope NAME DOMAINS SERVERS: one entry of `resolvectl status --json=short`.
scope() {
	local name="$1" domains="$2" servers="$3" key=ifname
	[[ ${name} != global ]] || key=scope
	# shellcheck disable=SC2086 # domains and servers are space-separated lists
	printf '{"%s":"%s","servers":[%s],"searchDomains":[%s]}' "${key}" "${name}" \
		"$(printf '{"addressString":"%s"}\n' ${servers} | paste -sd,)" \
		"$([[ -z ${domains} ]] || printf '{"name":"%s"}\n' ${domains} | paste -sd,)"
}

txt() {
	printf '{"key":{"class":1,"type":16,"name":"whoami.ipv4.akahelp.net"},"items":["%s","%s"]}\n' "$1" "$2"
}

warp_scope="$(scope global . '127.0.2.2 127.0.2.3')"
idle_link="$(scope eth0 '' 192.168.1.1)"

# A host with WARP carrying every lookup; each case then changes one thing.
healthy() {
	printf '[%s,%s]\n' "${warp_scope}" "${idle_link}" >"${DNSLEAK_STUBS}/status"
	txt ns 162.158.219.49 >"${DNSLEAK_STUBS}/answer"
	printf 'fl=1\nwarp=on\ngateway=on\n' >"${DNSLEAK_STUBS}/trace"
	printf '173.245.48.0/20\n162.158.0.0/15\n172.64.0.0/13' >"${DNSLEAK_STUBS}/ips-v4"
}

expect() {
	local name="$1" want_rc="$2" want_text="$3" output rc=0
	output="$("${SUT}" 2>&1)" || rc=$?
	if [[ ${rc} -ne ${want_rc} ]] || ! grep -qF -- "${want_text}" <<<"${output}"; then
		printf 'FAIL: %s: want exit %s and "%s", got exit %s:\n%s\n' \
			"${name}" "${want_rc}" "${want_text}" "${rc}" "${output}" >&2
		exit 1
	fi
	tests_passed=$((tests_passed + 1))
	healthy
}

status() { printf '[%s]\n' "$1" >"${DNSLEAK_STUBS}/status"; }
answer() { txt ns "$1" >"${DNSLEAK_STUBS}/answer"; }
trace() { printf 'warp=%s\ngateway=off\n' "$1" >"${DNSLEAK_STUBS}/trace"; }
missing() { rm "${DNSLEAK_STUBS}/$1"; }

healthy
expect "WARP proxy and Cloudflare resolver" 0 "Verdict: no leak seen"
grep -qF -- "--cache=no" "${DNSLEAK_STUBS}/query.argv" || {
	echo "FAIL: the probe may be answered from the cache" >&2
	exit 1
}
trace plus
expect "warp=plus" 0 "Verdict: no leak seen"
answer 172.71.255.255
expect "last address of a range" 0 "Verdict: no leak seen"

status "${idle_link}"
answer 9.9.9.9
expect "link server and foreign resolver" 2 "Verdict: leak"
status "${warp_scope},$(scope eth0 . 192.168.1.1)"
answer 172.72.0.0
expect "link shares every name, first address past a range" 2 "Verdict: leak"

status "${idle_link}"
expect "link server forwarding to 1.1.1.1" 1 "lookups can bypass"
status "${warp_scope},$(scope eth0 . 192.168.1.1)"
expect "link shares every name" 1 "names under . go to eth0"
status "${warp_scope},$(scope eth0 'lan corp.example' 192.168.1.1)"
expect "link takes some names" 1 "could not tell for every name: only names under lan corp.example go to eth0"
status "${warp_scope},$(scope eth0 lan 192.168.1.1)"
answer 9.9.9.9
expect "link takes some names, foreign resolver" 1 "could not tell for every name"
status "$(scope global . '127.0.2.2 192.168.1.1')"
expect "foreign server beside the proxy" 1 "names under . go to global"
status "$(scope global '' '127.0.2.2 127.0.2.3')"
expect "proxy without the route" 1 "no route to the WARP proxy"
answer 9.9.9.9
expect "WARP proxy and foreign resolver" 1 "outside Cloudflare's published ranges"

trace off
expect "WARP off" 1 "WARP is off"
trace off
answer 9.9.9.9
expect "WARP off still shows the resolver" 1 "Resolver: 9.9.9.9"
trace maybe
expect "unexpected trace value" 1 "did not say whether WARP is on"
echo '<html>' >"${DNSLEAK_STUBS}/trace"
expect "trace is not a trace" 1 "did not say whether WARP is on"
missing trace
expect "trace fails" 1 "did not say whether WARP is on"

missing answer
expect "probe fails" 1 "the resolver probe failed"
: >"${DNSLEAK_STUBS}/answer"
expect "probe is empty" 1 "the resolver probe failed"
answer 2400:cb00::1
expect "probe answers with something else" 1 "the resolver probe failed"
txt ns 9.9.9.9 >>"${DNSLEAK_STUBS}/answer"
expect "probe names two resolvers" 1 "the resolver probe failed"
answer 162.158.219.300
expect "probe answers with a bad octet" 1 "could not tell whether"
answer 192.168.1.1
expect "probe answers with a private address" 1 "could not tell whether"

missing ips-v4
expect "range list fails" 1 "could not tell whether"
: >"${DNSLEAK_STUBS}/ips-v4"
expect "range list is empty" 1 "could not tell whether"
echo '<html>' >>"${DNSLEAK_STUBS}/ips-v4"
expect "range list is not a list" 1 "could not tell whether"

missing status
expect "routing unreadable" 1 "did not report where it sends lookups"
missing status
answer 9.9.9.9
expect "routing unreadable with a foreign resolver" 1 "did not report where it sends lookups"
echo '{}' >"${DNSLEAK_STUBS}/status"
expect "routing has another shape" 1 "Verdict: could not tell"
status ''
expect "routing is empty" 1 "no route to the WARP proxy"

printf 'dnsleak: %d tests passed\n' "${tests_passed}"
