# shellcheck shell=bash
usage() {
	cat <<'EOF'
readpdf - extract OCR text from a PDF

Usage:
  readpdf [OPTIONS] INPUT.pdf [OUTPUT.txt]
  readpdf [OPTIONS] -o OUTPUT.txt INPUT.pdf

Arguments:
  INPUT.pdf             PDF to OCR.
  OUTPUT.txt            Optional text output path. Defaults to stdout.

Options:
  -p, --pages PAGES     Limit OCR to pages, ranges, or comma-separated selectors.
                        Examples: 3, 2-5, 1,3,7-10.
  -o, --output FILE     Write recognized text to FILE instead of stdout.
  -h, --help            Print this help and exit.
  --                    End the options, for a file name that starts with -.

Examples:
  readpdf scan.pdf
  readpdf scan.pdf scan.txt
  readpdf -o scan.txt scan.pdf
  readpdf -p 3 scan.pdf
  readpdf -p 1,3,7-10 scan.pdf scan.txt
EOF
}

pages=""
output=""
positional=()

while [[ $# -gt 0 ]]; do
	case "$1" in
	-p | --pages)
		if [[ -z "${2:-}" ]]; then
			echo "readpdf: missing value for $1" >&2
			exit 2
		fi
		pages="$2"
		shift 2
		;;
	--pages=*)
		pages="${1#*=}"
		if [[ -z "$pages" ]]; then
			echo "readpdf: --pages= requires a non-empty value" >&2
			exit 2
		fi
		shift
		;;
	-o | --output)
		if [[ -z "${2:-}" ]]; then
			echo "readpdf: missing value for $1" >&2
			exit 2
		fi
		output="$2"
		shift 2
		;;
	--output=*)
		output="${1#*=}"
		if [[ -z "$output" ]]; then
			echo "readpdf: --output= requires a non-empty value" >&2
			exit 2
		fi
		shift
		;;
	-h | --help)
		usage
		exit 0
		;;
	--)
		shift
		positional+=("$@")
		break
		;;
	-*)
		echo "readpdf: unknown option: $1" >&2
		echo "readpdf: see readpdf --help" >&2
		exit 2
		;;
	*)
		positional+=("$1")
		shift
		;;
	esac
done

if ((${#positional[@]} < 1 || ${#positional[@]} > 2)); then
	usage >&2
	exit 2
fi

input="${positional[0]}"
if [[ -n "$output" && ${#positional[@]} -eq 2 ]]; then
	echo "readpdf: output specified twice" >&2
	exit 2
fi
if [[ ${#positional[@]} -eq 2 ]]; then
	output="${positional[1]}"
fi

if [[ ! -f "$input" ]]; then
	echo "readpdf: input file not found: $input" >&2
	exit 1
fi

if [[ -n "$output" && "$output" != "-" && "$input" -ef "$output" ]]; then
	echo "readpdf: the output is the input file: $output" >&2
	exit 2
fi

# OCRmyPDF reads standard input for -.
if [[ "$input" == "-" ]]; then
	input="./-"
fi

if [[ -n "$output" && "$output" != "-" ]]; then
	mkdir -p -- "$(dirname -- "$output")"
fi

if [[ -z "$pages" ]]; then
	exec ocrmypdf -q --force-ocr "--sidecar=${output:--}" -- "$input" /dev/null
fi

# OCRmyPDF writes a placeholder for the pages that --pages leaves out. A form
# feed separates the pages.
sidecar="$(mktemp)"
trap 'rm -f -- "$sidecar"' EXIT
status=0
ocrmypdf -q --force-ocr "--pages=$pages" "--sidecar=$sidecar" -- "$input" /dev/null || status=$?

print_pages() {
	awk '
		BEGIN { RS = "\f" }
		!/^\[OCR skipped on page\(s\) [0-9]+(-[0-9]+)?\]$/ {
			printf "%s%s", separator, $0
			separator = RS
		}
		END {
			if (separator == "") {
				print "readpdf: the PDF has none of the chosen pages" >"/dev/stderr"
				exit 1
			}
		}
	' "$sidecar"
}

# Without a last form feed, awk leaves out a blank last page. A failure after the
# OCR leaves complete text, which is printed as without --pages.
if ((status == 0)) || [[ -s "$sidecar" ]]; then
	printf '\f' >>"$sidecar"
	# Filtered first, so that a missing page leaves the output file as it is. The x
	# keeps the newlines at the end.
	text="$(print_pages && printf x)"
	if [[ -n "$output" && "$output" != "-" ]]; then
		printf '%s' "${text%x}" >"$output"
	else
		printf '%s' "${text%x}"
	fi
fi
exit "$status"
