# shellcheck shell=bash
# Part of the Home Manager activation script. home.nix sets jq, nix_settings and
# empty_settings.
# shellcheck disable=SC2016,SC2154

settings_dir="$HOME/.config/1Password/settings"
settings_path="$settings_dir/settings.json"

mkdir -p "$settings_dir"

# In the same directory, so that mv renames it. From /tmp it would copy, and a
# copy that is cut off leaves a damaged file.
rm -f "$settings_dir"/.settings.json.??????
settings_tmp="$(mktemp "$settings_dir/.settings.json.XXXXXX")"
trap 'rm -f "$settings_tmp"' EXIT

# A copy that was cut off can have left an empty file, which jq accepts.
if [ -r "$settings_path" ] && [ -s "$settings_path" ]; then
	existing_settings="$settings_path"
else
	existing_settings="$empty_settings"
fi

if ! "$jq" \
	--slurpfile nixSettings "$nix_settings" \
	'. as $existing
  | $nixSettings[0] as $nix
  | ($existing * $nix)' \
	"$existing_settings" >"$settings_tmp"; then
	echo "ERROR: jq failed to merge 1Password settings" >&2
	exit 1
fi

if ! "$jq" empty "$settings_tmp" 2>/dev/null; then
	echo "ERROR: resulting 1Password settings are not valid JSON" >&2
	exit 1
fi

mv "$settings_tmp" "$settings_path"
chmod 600 "$settings_path"
