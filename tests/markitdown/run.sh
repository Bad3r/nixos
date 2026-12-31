# shellcheck shell=bash
# modules/apps/markitdown.nix sets the counts of its evaluations and the paths of what this runs.
# shellcheck disable=SC2154
set -o errexit -o nounset -o pipefail

if [ "$enabled_count" -ne 1 ]; then
	echo "expected 1 package when enabled, got $enabled_count" >&2
	exit 1
fi
if [ "$disabled_count" -ne 0 ]; then
	echo "expected 0 packages when disabled, got $disabled_count" >&2
	exit 1
fi
if [ "$override_matches" != "true" ]; then
	echo "explicit package override did not win" >&2
	exit 1
fi

python3 "$make_pdf" >sample.pdf
"$markitdown"/bin/markitdown sample.pdf >output.txt
if ! grep -Fxq 'MarkItDown PDF check' output.txt; then
	echo "PDF extraction output did not match:" >&2
	cat output.txt >&2
	exit 1
fi

python3 "$make_office"
for format in docx pptx xlsx; do
	"$markitdown"/bin/markitdown "sample.$format" >output.txt
	if ! grep -Fq "MarkItDown $format check" output.txt; then
		echo "$format extraction output did not match:" >&2
		cat output.txt >&2
		exit 1
	fi
done

bin_entries=$(ls -A "$markitdown"/bin)
if [ "$bin_entries" != "markitdown" ]; then
	echo "expected only bin/markitdown, found: $bin_entries" >&2
	exit 1
fi

touch "$out"
