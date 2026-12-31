# shellcheck shell=bash
# _activation.nix sets PATH, curl, agy and marketplace_plugins: a name, a
# marketplace and a reference for each plugin.
# shellcheck disable=SC2154
missing_plugins=()
for ((i = 0; i < ${#marketplace_plugins[@]}; i += 3)); do
	plugin_name=${marketplace_plugins[i]}
	plugin_marketplace=${marketplace_plugins[i + 1]}
	plugin_ref=${marketplace_plugins[i + 2]}
	plugin_dir="$HOME/.gemini/config/plugins/$plugin_name"
	if [ ! -d "$plugin_dir" ]; then
		missing_plugins+=("$plugin_ref")
	elif [ -s "$HOME/.gemini/config/config.json" ]; then
		actual_mp="$(jq -r --arg name "$plugin_name" '.plugins[$name].installedFrom.marketplace // ""' "$HOME/.gemini/config/config.json" 2>/dev/null || true)"
		if [ -n "$actual_mp" ] && [ "$actual_mp" != "$plugin_marketplace" ]; then
			echo "warning: installAntigravityPlugins: plugin '$plugin_name' installed from '$actual_mp', expected '$plugin_marketplace'" >&2
		fi
	fi
done
if [ "${#missing_plugins[@]}" -gt 0 ]; then
	if "$curl" --silent --show-error --fail --max-time 5 \
		--output /dev/null \
		https://www.gstatic.com/generate_204; then
		for plugin_ref in "${missing_plugins[@]}"; do
			run "$agy" plugin install "$plugin_ref" ||
				echo "warning: installAntigravityPlugins: failed to install $plugin_ref" >&2
		done
	else
		echo "warning: installAntigravityPlugins: network probe failed, skipping plugin install for: ${missing_plugins[*]}" >&2
	fi
fi
