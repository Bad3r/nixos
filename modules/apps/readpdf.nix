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
      text = ''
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
              if [[ -z "''${2:-}" ]]; then
                echo "readpdf: missing value for $1" >&2
                exit 2
              fi
              pages="$2"
              shift 2
              ;;
            --pages=*)
              pages="''${1#*=}"
              if [[ -z "$pages" ]]; then
                echo "readpdf: --pages= requires a non-empty value" >&2
                exit 2
              fi
              shift
              ;;
            -o|--output)
              if [[ -z "''${2:-}" ]]; then
                echo "readpdf: missing value for $1" >&2
                exit 2
              fi
              output="$2"
              shift 2
              ;;
            --output=*)
              output="''${1#*=}"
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

        if (( ''${#positional[@]} < 1 || ''${#positional[@]} > 2 )); then
          usage >&2
          exit 2
        fi

        input="''${positional[0]}"
        if [[ -n "$output" && ''${#positional[@]} -eq 2 ]]; then
          echo "readpdf: output specified twice" >&2
          exit 2
        fi
        if [[ ''${#positional[@]} -eq 2 ]]; then
          output="''${positional[1]}"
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
          "''${page_args[@]}" \
          "$sidecar_arg" \
          -- \
          "$input" \
          /dev/null
      '';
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
