/*
  Package: readpdf
  Description: Extract OCR text from PDFs using OCRmyPDF sidecar output.
  Repository: https://github.com/Bad3r/nixos

  Summary:
    * Provides a focused `readpdf` command for text extraction from image-based or broken-text-layer PDFs.
    * Defaults to stdout while still allowing explicit sidecar text files.

  Options:
    -p, --pages <pages>: Limit OCR to pages, ranges, or comma-separated selectors such as `3`, `2-5`, or `1,3,7-10`.
    -o, --output <file>: Write recognized text to a file instead of stdout.
    -h, --help: Print usage information.
    --: End the options, for a file name that starts with `-`.

  Notes:
    * Aliases: `pdf-cat`, `cat-pdf`.
*/
_:
let
  readpdfPackage =
    {
      writeShellApplication,
      coreutils,
      gawk,
      ocrmypdf,
    }:
    writeShellApplication {
      name = "readpdf";
      runtimeInputs = [
        ocrmypdf
        coreutils
        gawk
      ];
      text = builtins.readFile ./_readpdf.sh;
    };

  ReadPdfModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.readpdf.extended;
      readpdfWrapper = pkgs.callPackage readpdfPackage { ocrmypdf = cfg.package; };
    in
    {
      options.programs.readpdf.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable the readpdf OCR text extraction wrapper.";
        };

        package = lib.mkPackageOption pkgs "ocrmypdf" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ readpdfWrapper ];
        environment.shellAliases = {
          "pdf-cat" = "readpdf";
          "cat-pdf" = "readpdf";
        };
      };
    };
in
{
  flake.nixosModules.apps.readpdf = ReadPdfModule;

  perSystem =
    { pkgs, ... }:
    let
      ocrmypdfStub = pkgs.writeShellApplication {
        name = "ocrmypdf";
        text = ''
          printf '%s\n' "$@" >ocrmypdf.argv
          for arg in "$@"; do
            case "$arg" in
              --sidecar=/*)
                # Pages 2, 3, 5 and the blank 9 of 9.
                printf '%b' "''${OCR_TEXT-[OCR skipped on page(s) 1]\ftwo\n\fthree\n\f[OCR skipped on page(s) 4]\ffive\n\f[OCR skipped on page(s) 6-8]\f}" >"''${arg#--sidecar=}"
                ;;
            esac
          done
          exit "''${OCR_STATUS-0}"
        '';
      };
      subject = pkgs.callPackage readpdfPackage { ocrmypdf = ocrmypdfStub; };
    in
    {
      checks."apps/readpdf" =
        pkgs.runCommand "readpdf-check"
          {
            passthru.runtimeCheck = true;
            nativeBuildInputs = with pkgs; [
              coreutils
              diffutils
            ];
          }
          ''
            set -euo pipefail
            readpdf=${subject}/bin/readpdf
            : > -scan.pdf
            : > scan.pdf

            "$readpdf" -- -scan.pdf
            printf '%s\n' -q --force-ocr --sidecar=- -- -scan.pdf /dev/null | diff -u - ocrmypdf.argv

            : > -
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
            echo old > blank.txt
            OCR_TEXT= "$readpdf" -p 1 scan.pdf blank.txt
            [ ! -s blank.txt ]
            if OCR_TEXT='[OCR skipped on page(s) 1-3]' "$readpdf" -p 99 scan.pdf; then exit 1; fi
            echo old > missing.txt
            if OCR_TEXT='[OCR skipped on page(s) 1-3]' "$readpdf" -p 99 scan.pdf missing.txt; then exit 1; fi
            [ "$(<missing.txt)" = old ]

            echo pdf > source.pdf
            if "$readpdf" -p 1 source.pdf ./source.pdf; then exit 1; fi
            [ "$(<source.pdf)" = pdf ]

            "$readpdf" -o sub/out.txt scan.pdf
            [ -d sub ]
            printf '%s\n' -q --force-ocr --sidecar=sub/out.txt -- scan.pdf /dev/null | diff -u - ocrmypdf.argv

            touch "$out"
          '';
    };
}
