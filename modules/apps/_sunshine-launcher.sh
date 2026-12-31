# shellcheck shell=bash
# sunshine.nix sets ip_bin, awk_bin, mesh_interface, origins, web_ui_port, sunshine_bin and config_file.
# shellcheck disable=SC2016,SC2154
# Expose /run/opengl-driver/lib (e.g. libnvidia-encode.so.1 for NVENC) to the user service.
if [ -d /run/opengl-driver/lib ]; then
	export LD_LIBRARY_PATH="/run/opengl-driver/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi
mesh_ip=$("$ip_bin" -4 -o addr show dev "$mesh_interface" 2>/dev/null |
	"$awk_bin" '{ split($4, a, "/"); print a[1]; exit }')
if [ -n "$mesh_ip" ]; then
	mesh_origin="https://$mesh_ip:$web_ui_port"
	if [ -n "$origins" ]; then
		origins="$origins,$mesh_origin"
	else
		origins="$mesh_origin"
	fi
fi
if [ -n "$origins" ]; then
	exec "$sunshine_bin" "$config_file" "csrf_allowed_origins=$origins"
else
	exec "$sunshine_bin" "$config_file"
fi
