# shellcheck shell=bash
# _whatsappgo-launchers.nix sets the shell options, landrun, whatsappd, resolver,
# ca_bundle and transfer.
# shellcheck disable=SC2154
timezone=()
if [[ -e /etc/localtime ]]; then
	timezone=(--ro /etc/localtime)
fi
exec "$landrun" "${timezone[@]}" \
	--rox "$whatsappd" \
	--ro /etc/hosts --ro "$resolver" \
	--ro "$ca_bundle" \
	--ro /var/cache/whatsappgo-ui --rw "$transfer" \
	--rw /var/lib/whatsappgo --rw /var/cache/whatsappgo \
	--rw /run/whatsappgo --unix /run/whatsappgo \
	--env HOME=/var/lib/whatsappgo --env XDG_DATA_HOME=/var/lib \
	--env XDG_CACHE_HOME=/var/cache --env XDG_RUNTIME_DIR=/run \
	--env TMPDIR=/var/cache/whatsappgo \
	--env "SSL_CERT_FILE=$ca_bundle" \
	--connect-tcp 443 --connect-tcp 53 --connect-udp 53 \
	-- "$whatsappd" --notifications=false
