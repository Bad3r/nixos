# shellcheck shell=bash
# modules/apps/qbittorrent-webui.nix sets subject and subjectFailingOpen: the handler, and one whose xdg-open fails.
# shellcheck disable=SC2154
set -o errexit -o nounset -o pipefail
# An unmatched glob would otherwise stay a literal string and
# inflate the count below, masking a stage() regression.
shopt -s nullglob

mkdir staging
printf 'd8:announce0:e' >'a b%.torrent'
magnet='magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=a%26b&tr=udp%3A%2F%2Ft.invalid'

# A launcher passes a file:// URI, a magnet, and a path that does not
# exist; the missing one is reported without dropping the others.
rc=0
"$subject" "file://$PWD/a%20b%25.torrent" "$magnet" missing.torrent || rc=$?
if [ "$rc" -ne 1 ]; then
	echo "expected exit 1 for the missing file, got $rc" >&2
	exit 1
fi
grep -qxF 'Failed to stage missing.torrent in /proc/self/cwd/staging' notify-send.log

rc=0
"$subject" -missing.torrent 2>dash.err || rc=$?
if [ "$rc" -ne 1 ]; then
	echo "expected exit 1 for the leading-dash missing file, got $rc" >&2
	exit 1
fi
if grep -Fq 'basename:' dash.err; then
	echo "basename parsed -missing.torrent as an option" >&2
	cat dash.err >&2
	exit 1
fi
grep -qxF 'Failed to stage -missing.torrent in /proc/self/cwd/staging' notify-send.log

opened=$(cat xdg-open.log)
prefix='http://webui.invalid:8989/#download='
fragment=${opened#"$prefix"}
if [ "$fragment" = "$opened" ]; then
	echo "the handler opened $opened, not a #download= link" >&2
	exit 1
fi
jq -rn --arg fragment "$fragment" '$fragment | @urid' >links

staged=$(head -n 1 links)
staged=${staged#file://}
printf '%s\n' "file://$staged" "$magnet" | diff - links
cmp 'a b%.torrent' "$staged"
[ "$(stat -c %a "$staged")" = 640 ]
copies=(staging/*)
[ "${#copies[@]}" = 1 ]

rm xdg-open.log
"$subject"
[ "$(cat xdg-open.log)" = http://webui.invalid:8989 ]

for args in "" "$magnet"; do
	rm -f notify-send.log
	rc=0
	"$subjectFailingOpen" ${args:+"$args"} || rc=$?
	if [ "$rc" -ne 1 ]; then
		echo "expected exit 1 when xdg-open fails for '$args', got $rc" >&2
		exit 1
	fi
	grep -qxF 'Failed to open the Web UI at http://webui.invalid:8989' notify-send.log
done

touch "$out"
