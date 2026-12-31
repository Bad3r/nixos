# shellcheck shell=bash
# _request-filter.nix sets name, hosts, name_constraints and alt_names.
# shellcheck disable=SC2154
umask 077
cd "$STATE_DIRECTORY" || exit
if [ -d nssdb ] && [ -e root.pem ] && [ -e hosts ] && [ "$(cat hosts)" = "$hosts" ] &&
	openssl x509 -checkend 2592000 -noout -in server.pem >/dev/null 2>&1; then
	exit 0
fi

# A private temp dir of the unit, removed when the unit stops.
work="$(mktemp -d)"
openssl ecparam -name prime256v1 -genkey -noout -out "$work/root.key"
openssl req -x509 -new -key "$work/root.key" -out "$work/root.pem" -days 397 \
	-subj "/CN=$name local filter" \
	-addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
	-addext "keyUsage=critical,keyCertSign" \
	-addext "nameConstraints=critical,$name_constraints"
openssl ecparam -name prime256v1 -genkey -noout -out "$work/leaf.key"
openssl req -new -key "$work/leaf.key" -subj "/CN=${hosts%% *}" -out "$work/leaf.csr"
printf '%s\n' "subjectAltName=$alt_names" \
	"extendedKeyUsage=serverAuth" "basicConstraints=critical,CA:FALSE" >"$work/leaf.ext"
openssl x509 -req -in "$work/leaf.csr" -CA "$work/root.pem" -CAkey "$work/root.key" \
	-days 397 -extfile "$work/leaf.ext" -out "$work/leaf.pem"
shred -u "$work/root.key"

mkdir -p nssdb
[ -e nssdb/cert9.db ] || certutil -N -d sql:nssdb --empty-password
while certutil -D -d sql:nssdb -n "$name" 2>/dev/null; do :; done
certutil -A -d sql:nssdb -n "$name" -t C,, -i "$work/root.pem"
cat "$work/root.pem" >root.pem
cat "$work/leaf.key" "$work/leaf.pem" "$work/root.pem" >server.pem.new
mv server.pem.new server.pem
printf '%s\n' "$hosts" >hosts
