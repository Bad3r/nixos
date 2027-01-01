# shellcheck shell=bash
# _ci.nix sets certificates, port, proxy and STATE_DIRECTORY.
# shellcheck disable=SC2154
listening() { (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; }

if listening; then
	echo "claude-code-filter: port $port is already in use" >&2
	exit 1
fi

mkdir -p "$STATE_DIRECTORY"
chmod 700 "$STATE_DIRECTORY"
"$certificates"

log=$STATE_DIRECTORY/filter.log
setsid "${proxy[@]}" >"$log" 2>&1 </dev/null &
pid=$!

for _ in {1..150}; do
	if ! kill -0 "$pid" 2>/dev/null; then
		break
	fi
	if listening; then
		echo "claude-code-filter: listening on port $port"
		exit 0
	fi
	sleep 0.2
done
echo "claude-code-filter: did not start" >&2
cat "$log" >&2
kill "$pid" 2>/dev/null || true
exit 1
