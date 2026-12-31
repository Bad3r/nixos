# shellcheck shell=bash
# modules/apps/readpdf.nix sets readpdf, built with a stand-in for ocrmypdf.
# shellcheck disable=SC2154
set -euo pipefail
: >-scan.pdf
: >scan.pdf

"$readpdf" -- -scan.pdf
printf '%s\n' -q --force-ocr --sidecar=- -- -scan.pdf /dev/null | diff -u - ocrmypdf.argv

: >-
"$readpdf" -- -
printf '%s\n' -q --force-ocr --sidecar=- -- ./- /dev/null | diff -u - ocrmypdf.argv

"$readpdf" -o -out.txt -- -scan.pdf
printf '%s\n' -q --force-ocr --sidecar=-out.txt -- -scan.pdf /dev/null | diff -u - ocrmypdf.argv

"$readpdf" -p 1-2 -- -scan.pdf -out.txt
printf '%s\n' -q --force-ocr --pages=1-2 --sidecar= -- -scan.pdf /dev/null | diff -u - <(sed 's|^--sidecar=/.*|--sidecar=|' ocrmypdf.argv)

# Only the chosen pages, without placeholders for the others.
printf 'two\n\fthree\n\ffive\n\f' | diff -u - ./-out.txt
"$readpdf" -p 2,3,5,9 scan.pdf | diff -u ./-out.txt -

# A failure after the OCR keeps the text and the status.
status=0
OCR_STATUS=4 "$readpdf" -p 2,3,5,9 scan.pdf late.txt || status=$?
[ "$status" = 4 ]
diff -u ./-out.txt late.txt

# A blank page replaces old text, a missing page is an error.
echo old >blank.txt
OCR_TEXT="" "$readpdf" -p 1 scan.pdf blank.txt
[ ! -s blank.txt ]
if OCR_TEXT='[OCR skipped on page(s) 1-3]' "$readpdf" -p 99 scan.pdf; then exit 1; fi
echo old >missing.txt
if OCR_TEXT='[OCR skipped on page(s) 1-3]' "$readpdf" -p 99 scan.pdf missing.txt; then exit 1; fi
[ "$(<missing.txt)" = old ]

echo pdf >source.pdf
if "$readpdf" -p 1 source.pdf ./source.pdf; then exit 1; fi
[ "$(<source.pdf)" = pdf ]

"$readpdf" -o sub/out.txt scan.pdf
[ -d sub ]
printf '%s\n' -q --force-ocr --sidecar=sub/out.txt -- scan.pdf /dev/null | diff -u - ocrmypdf.argv

touch "$out"
