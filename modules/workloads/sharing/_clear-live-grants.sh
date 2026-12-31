# shellcheck shell=bash
# grants.nix sets the shell options, PATH, destroy_table, mark and route_preference.
# shellcheck disable=SC2154

mkdir -p /run/workloads
umask 077
exec 9>>/run/workloads/grantd.lock
chmod 0600 /run/workloads/grantd.lock
flock 9
rm -f /run/workloads/vsock-grants.json
tables=$(nft -j list tables inet)
if jq -e 'any(.nftables[]; .table.name == "workload_grants")' <<<"$tables" >/dev/null; then
	nft flush set inet workload_grants grants
	nft flush set inet workload_grants sources
fi
if [ "$destroy_table" = true ]; then
	if ! deleted=$(conntrack -D -f ipv4 -m "$mark" 2>&1); then
		case $deleted in
		*"0 flow entries have been deleted"*) ;;
		*)
			echo "$deleted" >&2
			exit 1
			;;
		esac
	fi
	nft destroy table inet workload_grants
fi
ip -j -4 rule show pref "$route_preference" | jq -r '
  .[] | del(.iif_detached) | select(keys == ["dst","iif","priority","src","table"])
  | select(.table == "main" and (.iif | test("^vn-[a-z0-9-]{1,12}$")))
  | select([.src,.dst] | all(test("^[0-9]+([.][0-9]+){3}$")))
  | "rule del pref \(.priority) iif \(.iif) from \(.src) to \(.dst) lookup main"
' | ip -4 -batch -
