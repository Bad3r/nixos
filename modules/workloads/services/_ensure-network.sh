# shellcheck shell=bash
# units.nix sets the shell options, PATH, name, bridge, owner_label, spec_hash and create_args.
# shellcheck disable=SC2154

# Network units and container starts run this concurrently.
exec 9>"/run/lock/workloads-podman-net-$name.lock"
flock 9
if podman network exists "$name"; then
	spec=$(podman network inspect --format "{{index .Labels \"$owner_label\"}}" "$name")
	if [ -z "$spec" ]; then
		echo "Podman network $name exists without the $owner_label label; remove or rename it" >&2
		exit 1
	fi
	if [ "$spec" = "$spec_hash" ]; then
		exit 0
	fi
	# Fails while a container is attached.
	podman network rm "$name"
elif ip link show dev "$bridge" >/dev/null 2>&1; then
	# netavark would adopt the bridge and skip its route_localnet setup.
	echo "$bridge exists but no labelled Podman network owns it; remove it first" >&2
	exit 1
fi
podman network create "${create_args[@]}"
