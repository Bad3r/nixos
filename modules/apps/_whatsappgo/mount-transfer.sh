# shellcheck shell=bash
# _whatsappgo-launchers.nix sets the shell options, setfacl, getent, coreutils,
# util_linux, transfer, mount_root, mount_point, owner_uid and owner_gid.
# shellcheck disable=SC2154

# Strip any legacy default ACL from earlier setups so UMask=0077 applies cleanly.
"$setfacl" -b "$transfer"
if "$util_linux/mountpoint" -q "$mount_point"; then
	exit 0
fi
"$coreutils/install" -d -m 0700 "$mount_root" "$mount_point"
app_uid=$("$coreutils/id" -u whatsappgo)
app_gid=$("$coreutils/id" -g whatsappgo)
transfer_gid=$("$getent" group whatsappgo-transfer | "$coreutils/cut" -d: -f3)
exec "$util_linux/mount" --bind \
	--map-users "0:0:1" \
	--map-users "$owner_uid:$app_uid:1" \
	--map-groups "$owner_gid:$app_gid:1" \
	--map-groups "$transfer_gid:$transfer_gid:1" \
	-o nodev,nosuid,noexec \
	"$transfer" "$mount_point"
