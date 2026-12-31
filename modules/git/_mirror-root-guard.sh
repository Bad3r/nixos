# shellcheck shell=bash
# local-mirrors-root.service writes the stamp only while the volume with the
# mirrors is mounted. The folder itself, or its mode, does not prove that.
# The caller defines log.
require_mirror_root() {
	local root="$1" stamp="$2" prefix="${3:-}"
	if [ ! -e "$root/$stamp" ]; then
		log "${prefix}mirror root $root was not provisioned by local-mirrors-root.service, is the volume mounted?"
		exit 1
	fi
}
