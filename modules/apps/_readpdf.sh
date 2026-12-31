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
    -p|--pages)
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
    -o|--output)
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
    -h|--help)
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

if (( ${#positional[@]} < 1 || ${#positional[@]} > 2 )); then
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

# OCRmyPDF reads standard input for -.
if [[ "$input" == "-" ]]; then
  input="./-"
fi

page_args=()
if [[ -n "$pages" ]]; then
  page_args=("--pages=$pages")
fi

sidecar_arg="--sidecar=-"
if [[ -n "$output" && "$output" != "-" ]]; then
  mkdir -p -- "$(dirname -- "$output")"
  sidecar_arg="--sidecar=$output"
fi

exec ocrmypdf \
  -q \
  --force-ocr \
  "${page_args[@]}" \
  "$sidecar_arg" \
  -- \
  "$input" \
  /dev/null
