# shellcheck shell=bash
# Run with a filter that starts echo instead of tcpdump: FILTER
set -euo pipefail
filter=$1

[ "$(id -u)" -ne 0 ] || {
	echo "FAIL: the filter lets root use -z, so this needs another user" >&2
	exit 1
}

while read -r -a args; do
	if "$filter" "${args[@]}" 2>/dev/null; then
		echo "FAIL: passed ${args[*]}" >&2
		exit 1
	fi
done <<'EOF'
-z cmd
-nz cmd
-bz cmd
-zcmd
-b -z cmd
port 80 -z cmd
-w file -z cmd
--help -z cmd
--interface -- -z cmd -i lo
--interface -i -z cmd -i lo
--interface -w -z cmd -i lo
--snapshot-length -- -nz cmd
EOF

while read -r -a args; do
	[ "$("$filter" "${args[@]}")" = "${args[*]}" ] || {
		echo "FAIL: refused or changed ${args[*]}" >&2
		exit 1
	}
done <<'EOF'
-i lo -G 1 -w file.pcap
-iz0 -c 5
-wz.pcap -r -
--interface z0 -Z user port 80
EOF
