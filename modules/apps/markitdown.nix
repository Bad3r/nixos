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
            enabled_count=${toString enabledCount}
            disabled_count=${toString disabledCount}
            override_matches=${pkgs.lib.boolToString overrideMatches}
            markitdown=${defaultPkg}
            make_pdf=${../../tests/markitdown/make_pdf.py}
            make_office=${../../tests/markitdown/make_office.py}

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

            python3 "$make_pdf" sample.pdf
            "$markitdown"/bin/markitdown sample.pdf > output.txt
            if ! grep -Fxq 'MarkItDown PDF check' output.txt; then
              echo "PDF extraction output did not match:" >&2
              cat output.txt >&2
              exit 1
            fi

            python3 "$make_office"
            for format in docx pptx xlsx; do
              "$markitdown"/bin/markitdown "sample.$format" > output.txt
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
          '';
    };
}
