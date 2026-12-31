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
      ocrmypdf,
    }:
    writeShellApplication {
      name = "readpdf";
      runtimeInputs = [
        ocrmypdf
        coreutils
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
            printf '%s\n' -q --force-ocr --pages=1-2 --sidecar=-out.txt -- -scan.pdf /dev/null | diff -u - ocrmypdf.argv

            "$readpdf" -o sub/out.txt scan.pdf
            [ -d sub ]
            printf '%s\n' -q --force-ocr --sidecar=sub/out.txt -- scan.pdf /dev/null | diff -u - ocrmypdf.argv

            touch "$out"
          '';
    };
}
