# shellcheck shell=busybox
# Init of the session guests. modules/workloads/vms/checks.nix sets busybox,
# session_modules, udhcpc_script, send_frame, probe_mac and peer_mac. The kernel command
# line sets role, peer and host.
# shellcheck disable=SC2154
export PATH="$busybox"/bin
mkdir -p /proc /sys /dev
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev
exec >/dev/ttyS0 2>&1
while read -r module; do
	insmod "$session_modules/$module"
done <"$session_modules"/order
# shellcheck disable=SC2013 # The arguments are the words of one line.
for arg in $(cat /proc/cmdline); do
	case "$arg" in
	sbx.role=*) role=${arg#*=} ;;
	sbx.peer=*) peer=${arg#*=} ;;
	sbx.host=*) host=${arg#*=} ;;
	esac
done
ip link set lo up
ip link set eth0 up
if [ "$role" = intruder ]; then
	udhcpc -i eth0 -n -q -t 3 -T 1 -s "$udhcpc_script" || echo "SBX intruder-done"
else
	udhcpc -i eth0 -n -q -t 30 -T 2 -O mtu -x "hostname:$role" -s "$udhcpc_script" || echo "SBX no lease"
fi
if [ "$role" = probe ]; then
	gateway=$(ip route | awk '/^default/ { print $3 }')
	check() { if "$@" >/dev/null 2>&1; then echo ok; else echo blocked; fi; }
	# The lease binding follows the DHCP ACK by a moment.
	for _ in 1 2 3 4 5 6 7 8 9 10; do ping -c 1 -W 1 "$gateway" >/dev/null 2>&1 && break; done
	echo "SBX gateway-ping=$(check ping -c 1 -W 3 "$gateway")"
	echo "SBX gateway-tcp=$(check nc -z -w 3 "$gateway" 53)"
	echo "SBX host-name=$(check nslookup -type=a host.vm "$gateway")"
	echo "SBX peer-name=$(check nslookup -type=a peer "$gateway")"
	echo "SBX gateway-http=$(check wget -q -T 3 -O /dev/null "http://$gateway:8080/")"
	echo "SBX host-http=$(check wget -q -T 3 -O /dev/null "http://$host:8080/")"
	echo "SBX peer-ping=$(check ping -c 2 -W 3 "$peer")"
	# The host counts UDP to port 4444 by source address.
	echo own | nc -u -w 1 "$gateway" 4444
	ip addr add "$peer/32" dev eth0
	arping -U -c 2 -I eth0 -s "$peer" "$gateway" >/dev/null 2>&1
	echo spoof | nc -u -w 1 -s "$peer" "$gateway" 4444
	ip addr del "$peer/32" dev eth0
	echo "SBX own-tcp=$(check nc -z -w 3 "$gateway" 53)"
	own=$(cat /lease-ip)
	# From this port's own MAC and pair, an ARP whose sender MAC is the peer's.
	echo "SBX arp-sha-sent=$(check "$send_frame" eth0 "$probe_mac" ff:ff:ff:ff:ff:ff 0806 "$peer_mac" "$own" "$gateway")"
	# Link-local IPv4 reaches the host stack on this port's tap, not on the bridge.
	for group in 00 03 0e; do
		echo "SBX linklocal-ip-sent=$(check "$send_frame" eth0 "$probe_mac" 01:80:c2:00:00:$group 0800 "$own" "$gateway")"
	done
	# The peer's MAC from this port: link-local, then ARP with the peer's leased pair.
	echo "SBX linklocal-sent=$(check "$send_frame" eth0 "$peer_mac" 01:80:c2:00:00:0e 88cc)"
	ip link set eth0 down
	ip link set eth0 address "$peer_mac"
	ip link set eth0 up
	ip addr add "$peer/32" dev eth0
	arping -U -c 2 -I eth0 -s "$peer" "$gateway" >/dev/null 2>&1
	echo "SBX done"
fi
while :; do sleep 3600; done
