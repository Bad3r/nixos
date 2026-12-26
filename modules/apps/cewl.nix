/*
  Package: cewl
  Description: Custom wordlist generator for spidering sites and extracting words, emails, and document metadata.
  Homepage: https://digi.ninja/projects/cewl.php/
  Documentation: https://digi.ninja/projects/cewl.php/
  Repository: https://github.com/digininja/CeWL

  Summary:
    * Crawls a target site to build custom wordlists for password auditing and content analysis.
    * Can also extract email addresses and author metadata from pages and linked documents.

  Options:
    -d <x>: Set crawl depth; defaults to 2.
    -m <x>: Set the minimum word length included in the output list.
    -w <file>: Write the generated wordlist to a file instead of stdout.
    -a: Include author and document metadata discovered during crawling.
    --allowed: Restrict followed paths to URLs matching a regular expression.
    --with-numbers: Keep words that contain digits instead of letters only.
*/
_:
let
  CewlModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.cewl.extended;
    in
    {
      options.programs.cewl.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable cewl.";
        };

        package = lib.mkPackageOption pkgs "cewl" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  flake.nixosModules.apps.cewl = CewlModule;
}
