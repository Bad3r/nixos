/*
  Package: markitdown
  Description: Python tool for converting files and office documents to Markdown.
  Repository: https://github.com/microsoft/markitdown

  Summary:
    * Converts PDF, Word, PowerPoint, Excel, images, audio, HTML, CSV, JSON, XML, ZIP, EPubs, and YouTube URLs to Markdown.
    * Extensible via plugins; optionally integrates with Azure Document Intelligence and Azure Content Understanding for enhanced OCR and extraction.

  Options:
    -o <file>: Write output to a file instead of stdout.
    -d: Enable Azure Document Intelligence for conversion.
    -e <endpoint>: Azure Document Intelligence endpoint URL.
    --use-plugins: Enable installed plugins during conversion.
    --list-plugins: List available installed plugins.
    --use-cu: Use Azure Content Understanding for conversion.
    --cu-endpoint <endpoint>: Azure Content Understanding endpoint URL.
*/
_:
let
  MarkitdownModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.markitdown.extended;
      inherit (pkgs.python3Packages) markitdown;
      # nixpkgs leaves out the converters of these formats.
      python = pkgs.python3.withPackages (
        ps:
        [ ps.markitdown ]
        ++ lib.concatMap (extra: ps.markitdown.optional-dependencies.${extra}) [
          "pdf"
          "docx"
          "pptx"
          "xlsx"
          "xls"
        ]
      );
    in
    {
      options.programs.markitdown.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable markitdown.";
        };

        package = lib.mkOption {
          type = lib.types.package;
          default =
            pkgs.runCommandLocal "markitdown-${markitdown.version}" { inherit (markitdown) pname version meta; }
              ''
                mkdir -p "$out/bin"
                ln -s ${lib.getExe' python "markitdown"} "$out/bin/markitdown"
              '';
          defaultText = lib.literalMD "MarkItDown with the PDF, Word, PowerPoint and Excel extras";
          description = "The markitdown package to install.";
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  flake.nixosModules.apps.markitdown = MarkitdownModule;

  perSystem =
    { pkgs, ... }:
    let
      evalMarkitdown =
        moduleConfig:
        (pkgs.lib.evalModules {
          modules = [
            MarkitdownModule
            {
              options.environment.systemPackages = pkgs.lib.mkOption {
                type = pkgs.lib.types.listOf pkgs.lib.types.package;
                default = [ ];
              };
              config._module.args = { inherit pkgs; };
            }
            moduleConfig
          ];
        }).config;
      enabled = evalMarkitdown { programs.markitdown.extended.enable = true; };
      disabled = evalMarkitdown { programs.markitdown.extended.enable = false; };
      customPkg = pkgs.emptyDirectory;
      overridden = evalMarkitdown {
        programs.markitdown.extended = {
          enable = true;
          package = customPkg;
        };
      };
      defaultPkg = builtins.head enabled.environment.systemPackages;
      enabledCount = builtins.length enabled.environment.systemPackages;
      disabledCount = builtins.length disabled.environment.systemPackages;
      overrideMatches = overridden.environment.systemPackages == [ customPkg ];
    in
    {
      # Opts this check into the "Run runtime check suites" step in
      # .github/workflows/check.yml; passthru keeps the flag out of the hash.
      checks."apps/markitdown-formats" =
        pkgs.runCommandLocal "markitdown-formats-check"
          {
            passthru.runtimeCheck = true;
            nativeBuildInputs = [
              pkgs.coreutils
              pkgs.gnugrep
              (pkgs.python3.withPackages (ps: [
                ps.openpyxl
                ps.python-docx
                ps.python-pptx
              ]))
            ];
          }
          ''
            set -o errexit -o nounset -o pipefail

            if [ "${toString enabledCount}" -ne 1 ]; then
              echo "expected 1 package when enabled, got ${toString enabledCount}" >&2
              exit 1
            fi
            if [ "${toString disabledCount}" -ne 0 ]; then
              echo "expected 0 packages when disabled, got ${toString disabledCount}" >&2
              exit 1
            fi
            if [ "${pkgs.lib.boolToString overrideMatches}" != "true" ]; then
              echo "explicit package override did not win" >&2
              exit 1
            fi

            cat > make-pdf.py <<'EOF'
            import sys

            stream = b"BT /F1 12 Tf 72 720 Td (MarkItDown PDF check) Tj ET\n"
            objects = [
                b"1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n",
                b"2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n",
                b"3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>\nendobj\n",
                b"4 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n",
                (
                    f"5 0 obj\n<< /Length {len(stream)} >>\nstream\n".encode("ascii")
                    + stream
                    + b"endstream\nendobj\n"
                ),
            ]
            parts = [b"%PDF-1.4\n"]
            offsets = []
            pos = len(parts[0])
            for obj in objects:
                offsets.append(pos)
                parts.append(obj)
                pos += len(obj)
            xref_pos = pos
            xref = [f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode("ascii")]
            for offset in offsets:
                xref.append(f"{offset:010d} 00000 n \n".encode("ascii"))
            trailer = (
                f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\n"
                f"startxref\n{xref_pos}\n%%EOF\n"
            ).encode("ascii")
            with open(sys.argv[1], "wb") as handle:
                handle.write(b"".join(parts + xref + [trailer]))
            EOF

            python3 make-pdf.py sample.pdf
            ${defaultPkg}/bin/markitdown sample.pdf > output.txt
            if ! grep -Fxq 'MarkItDown PDF check' output.txt; then
              echo "PDF extraction output did not match:" >&2
              cat output.txt >&2
              exit 1
            fi

            cat > make-office.py <<'EOF'
            import docx, openpyxl, pptx

            document = docx.Document()
            document.add_paragraph("MarkItDown docx check")
            document.save("sample.docx")
            slides = pptx.Presentation()
            slide = slides.slides.add_slide(slides.slide_layouts[0])
            slide.shapes.title.text = "MarkItDown pptx check"
            slides.save("sample.pptx")
            workbook = openpyxl.Workbook()
            workbook.active.append(["MarkItDown xlsx check"])
            workbook.save("sample.xlsx")
            EOF
            python3 make-office.py
            for format in docx pptx xlsx; do
              ${defaultPkg}/bin/markitdown "sample.$format" > output.txt
              if ! grep -Fq "MarkItDown $format check" output.txt; then
                echo "$format extraction output did not match:" >&2
                cat output.txt >&2
                exit 1
              fi
            done

            bin_entries=$(ls -A ${defaultPkg}/bin)
            if [ "$bin_entries" != "markitdown" ]; then
              echo "expected only bin/markitdown, found: $bin_entries" >&2
              exit 1
            fi

            touch "$out"
          '';
    };
}
