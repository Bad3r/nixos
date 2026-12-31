# shellcheck shell=bash
# qbittorrent.nix sets gateway, source_address and webui_url.
# shellcheck disable=SC2154
mapped() {
	natpmpc -a 1 0 "$1" 60 -g "$gateway" |
		sed -n 's/^Mapped public port \([0-9]*\) protocol .*/\1/p'
}
last=""
while :; do
	udp=$(mapped udp)
	tcp=$(mapped tcp)
	if [ -n "$udp" ] && [ "$udp" = "$tcp" ]; then
		if [ "$udp" != "$last" ]; then
			# Bounded: a Web UI that accepted the TCP connection but
			# never answers (stalled recheck, hung alert loop) must
			# not block this loop past the next mapping's 60 s lease.
			if curl -fsS -o /dev/null --max-time 10 \
				--interface "host!$source_address" \
				--data-urlencode "json={\"listen_port\":$udp}" \
				"$webui_url"/api/v2/app/setPreferences; then
				echo "listen port set to $udp"
				last=$udp
			else
				echo "could not set listen port $udp through the Web UI" >&2
			fi
		fi
		sleep 45
	else
		echo "NAT-PMP mapping failed (udp '$udp', tcp '$tcp')" >&2
		last=""
		sleep 10
	fi
done
