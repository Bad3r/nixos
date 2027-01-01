# shellcheck shell=bash
# modules/agents/claude-code/checks.nix puts the CI filter and a stand-in claude on PATH.
# shellcheck disable=SC2154
export RUNNER_TEMP=$PWD HOME=$PWD
claude-code-filter

env=$(claude)
for line in DISABLE_TELEMETRY=1 DISABLE_ERROR_REPORTING=1 HTTPS_PROXY=http://127.0.0.1:18094 \
	"NODE_EXTRA_CA_CERTS=$PWD/claude-code-filter/root.pem"; do
	grep -qxF "$line" <<<"$env" || {
		echo "FAIL: claude starts without $line" >&2
		exit 1
	}
done

# answers STATUS URL
answers() {
	local got
	got=$(curl --silent --output /dev/null --write-out '%{http_code}' --max-time 20 \
		--proxy http://127.0.0.1:18094 --cacert claude-code-filter/root.pem --data '{}' "$2" || true)
	if [ "$got" != "$1" ]; then
		echo "FAIL: $2 answered $got, expected $1" >&2
		exit 1
	fi
}

answers 403 https://claude.ai/api/organizations/x/device_check_token
answers 403 https://api.anthropic.com/api/eval/sdk-key
answers 403 https://api.anthropic.com/api/eval-authed/sdk-key
answers 202 https://api.anthropic.com/api/event_logging/v2/batch
answers 202 https://api.anthropic.com/api/claude_code/metrics
answers 202 https://http-intake.logs.us5.datadoghq.com/api/v2/logs
answers 202 https://browser-intake-us5-datadoghq.com/api/v2/logs
# Passed on, so there is no answer here.
answers 502 https://api.anthropic.com/v1/messages
answers 502 https://api.anthropic.com/api/evaluate
# A second filter cannot take the port, and says so.
if claude-code-filter; then
	echo "FAIL: a second filter started on the same port" >&2
	exit 1
fi
touch "$out"
