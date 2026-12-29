/*
  Package: browser-fetch
  Description: Fetch a web page with a browser's TLS fingerprint and Camoucat's cookie jar.
  Homepage: https://github.com/Bad3r/nixos
  Documentation: https://github.com/Bad3r/nixos/blob/main/docs/apps/browser-fetch/README.md
  Repository: https://github.com/Bad3r/nixos

  Summary:
    * Requests the page through curl-impersonate's Firefox profile with the cookies of Camoucat's profile, and writes back what the site sets.
    * Renders bot challenges and script-built pages in Camoucat on a private display, with one persistent profile and fingerprint.
    * Prints the page as Markdown, as its source or as numbered lines, or the WebFetch record as JSON.

  Options:
    --json: Print the WebFetch record as JSON instead of the page text.
    --raw: Give an HTML page's source, or its DOM after a render, instead of Markdown.
    --lines: Give numbered lines with numbered link markers; --json adds the links' URLs.
    --offset N / --max-chars N: Print the text from code unit N, at most N code units.
    --browser auto|never|always: When to render in Camoucat (default auto).
    --screenshot / --full-page: Render, save a PNG of the window or the full page and print its path.
    --deadline SECONDS: How long the whole fetch may take (default 240).
    --no-cookies: Neither read nor write Camoucat's cookie jar.
    --save-dir DIR: Where binary bodies are saved (default ~/.cache/browser-fetch).
    --public-only / --allow-address ADDRESS: Refuse addresses that are not public, but for the ones allowed.
    local-addresses URL: Print which addresses of the URL's host are not public.
    login [URL]: Open URL (default https://kagi.com/signin) in a Camoucat window on this display to sign in by hand; closing it saves the cookies to the jar.
*/
_:
let
  BrowserFetchModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.browser-fetch.extended;
    in
    {
      options.programs.browser-fetch.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable the browser-fetch command line.";
        };

        package = lib.mkPackageOption pkgs "browser-fetch" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  flake.nixosModules.apps.browser-fetch = BrowserFetchModule;

  perSystem =
    { pkgs, ... }:
    {
      # run the unit tests in CI
      checks."apps/browser-fetch" =
        pkgs.runCommand "browser-fetch-check"
          {
            passthru.runtimeCheck = true;
            package = pkgs.callPackage ../../packages/browser-fetch { };
          }
          ''
            test -x "$package/bin/browser-fetch"
            touch "$out"
          '';
    };
}
