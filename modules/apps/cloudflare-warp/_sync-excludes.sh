# shellcheck shell=bash
# nixos.nix sets account_id_file, api_token_file, exclude_list, base_excludes, exclude_file,
# routed_file and profile_name.
# shellcheck disable=SC2154

shopt -s inherit_errexit

# A connecting warp-svc holds traffic outside the tunnel, and its
# applied list is current only once it is Connected.
warp_active=false
check_later=false
if systemctl is-active --quiet cloudflare-warp.service; then
	warp_active=true
	for ((try = 0; ; try++)); do
		status=$(warp-cli --accept-tos -j status 2>/dev/null | jq -r '
			if .status == "Disconnected" and any(..; . == "Manual") then "Manual" else .status // empty end
		') || status=
		[[ $status == Connected ]] && break
		# A manual disconnect holds until the next boot, so waiting is no use. The
		# list goes out now, and a later run checks what the client applies.
		if [[ $status == Manual ]]; then
			warp_active=false
			check_later=true
			break
		fi
		if ((try == 90)); then
			echo "warp-svc did not reach Connected within 180 s, last status: $status" >&2
			exit 1
		fi
		sleep 2
	done
fi

api="https://api.cloudflare.com/client/v4/accounts/$(<"$account_id_file")/devices"

# The bearer header goes through a file descriptor so the token stays out of argv.
cf() {
	local method=$1 path=$2 response
	shift 2
	response=$(curl -sS --max-time 30 -X "$method" "$@" \
		-H @<(printf 'Authorization: Bearer %s\n' "$(<"$api_token_file")") \
		-H 'Content-Type: application/json' "$api$path")
	if ! jq -e .success <<<"$response" >/dev/null; then
		echo "$method $path failed: $(jq -c .errors <<<"$response")" >&2
		return 1
	fi
	jq -c .result <<<"$response"
}

want=$(python3 -I "$exclude_list" \
	"$base_excludes" \
	"$exclude_file" "$routed_file")
id=$(cf GET /policies | jq -r --arg name "$profile_name" '.[] | select(.name == $name) | .policy_id')
if [[ -z $id ]]; then
	echo "no device profile named $profile_name" >&2
	exit 1
fi
have=$(cf GET "/policy/$id/exclude")
# Cloudflare returns the list and each entry's keys in its own order;
# jq compares objects by key, so the two compare as sets of entries.
changes=$(jq -rs '
  def canon: map(with_entries(select(.value != null and .value != ""))) | sort;
  (.[0] | canon) as $want | (.[1] | canon) as $have
  | (($want - $have)[] | "+ \(.)"), (($have - $want)[] | "- \(.)")
' <<<"$want$have")
if [[ -z $changes ]]; then
	echo "$profile_name exclude list matches the declared one"
else
	echo "$changes"
	cf PUT "/policy/$id/exclude" --data-binary @- <<<"$want" >/dev/null
	echo "replaced the $profile_name exclude list"
fi

# warp-svc can keep a previous list past Cloudflare's propagation
# window; a daemon that is not running loads the current one at start.
if $warp_active; then
	ips=$(warp-cli --accept-tos -j tunnel ip list)
	hosts=$(warp-cli --accept-tos -j tunnel host list)
	applied=$(jq -sc '[.[0].routes[].value, .[1].hosts[].value] | unique' <<<"$ips$hosts")
	if [[ $applied != "$(jq -c 'map(.address // .host) | unique' <<<"$want")" ]]; then
		echo "warp-svc applies a different exclude list; restarting it"
		systemctl try-restart --no-block cloudflare-warp.service
	fi
fi

# The failure makes systemd run this again until WARP is connected.
if $check_later; then
	echo "WARP is disconnected by hand; the list that it applies gets checked once it is connected" >&2
	exit 1
fi
