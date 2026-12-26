/*
  Package: playwright
  Description: Web testing and browser automation framework with a unified API for Chromium, Firefox, and WebKit.
  Homepage: https://playwright.dev
  Documentation: https://playwright.dev/docs/browsers
  Repository: https://github.com/microsoft/playwright

  Summary:
    * Provides the Playwright CLI for running tests, generating scripts, and interactive browser automation.

  Options:
    test: Run end-to-end tests with Playwright Test.
    open: Launch an interactive browser session for manual inspection.
    codegen: Record interactions and generate Playwright scripts.
    --channel <channel>: Choose a Chromium-based browser channel such as `chrome`.
    --user-data-dir <directory>: Persist session data in a dedicated profile path.

  Notes:
    * `test` takes its browser from `playwright.config.*`.
*/
_:
let
  PlaywrightModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.playwright.extended;
      browserExecutable =
        if cfg.browser == "google-chrome" then
          lib.getExe config.programs.google-chrome.extended.package
        else
          lib.getExe pkgs.chromium;

      wrappedPlaywright = pkgs.writeShellApplication {
        name = "playwright";
        runtimeInputs = [
          pkgs.coreutils
          cfg.package
        ];
        text = /* bash */ ''
          set -euo pipefail

          playwright_bin="${lib.getExe cfg.package}"

          command_name=""
          if [ "$#" -gt 0 ]; then
            command_name="$1"
            shift
          fi

          args=("$@")
          extra_args=()

          has_flag() {
            local flag="$1"
            for arg in "''${args[@]}"; do
              if [ "$arg" = "$flag" ]; then
                return 0
              fi
              case "$arg" in
                "$flag"=*)
                  return 0
                  ;;
              esac
            done
            return 1
          }

          case "$command_name" in
            open|codegen)
              # Playwright uses this path for any browser, so an explicit choice goes
              # without it. --channel=chrome looks only in /opt/google/chrome.
              if ! has_flag "--browser" && ! has_flag "-b" && ! has_flag "--channel"; then
                extra_args+=("--browser=chromium")
                export PWTEST_CLI_EXECUTABLE_PATH="${browserExecutable}"
              fi

              ${lib.optionalString cfg.useDedicatedProfile ''
                if ! has_flag "--user-data-dir"; then
                  profile_dir="''${XDG_CACHE_HOME:-$HOME/.cache}/${cfg.profileDirectory}"
                  mkdir -p "$profile_dir"
                  extra_args+=("--user-data-dir=$profile_dir")
                fi
              ''}
              ;;
          esac

          if [ -n "$command_name" ]; then
            exec "$playwright_bin" "$command_name" "''${extra_args[@]}" "''${args[@]}"
          fi

          exec "$playwright_bin" "''${args[@]}"
        '';
      };
    in
    {
      options.programs.playwright.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable playwright.";
        };

        package = lib.mkPackageOption pkgs "playwright-test" { };

        browser = lib.mkOption {
          type = lib.types.enum [
            "google-chrome"
            "chromium"
          ];
          default = "google-chrome";
          description = ''
            Browser that `open` and `codegen` start when the call names none.
            The wrapper passes its path in `PWTEST_CLI_EXECUTABLE_PATH`.
            `screenshot` and `pdf` use the Chromium bundled with Playwright.
          '';
        };

        useDedicatedProfile = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Whether to pass `--user-data-dir` to `open` and `codegen`.
            This keeps automation data in an isolated profile.
            The browser allows one session per profile at a time.
            Pass another `--user-data-dir` for a second one.
          '';
        };

        profileDirectory = lib.mkOption {
          type = lib.types.str;
          default = "ms-playwright/playwright-cli-profile";
          description = ''
            Relative profile directory under ''${XDG_CACHE_HOME:-$HOME/.cache}
            used when `useDedicatedProfile` is enabled.
          '';
          example = "ms-playwright/playwright-work-profile";
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ wrappedPlaywright ];

        programs.google-chrome.extended.enable = lib.mkIf (cfg.browser == "google-chrome") (
          lib.mkOverride 1050 true
        );
      };
    };
in
{
  flake.nixosModules.apps.playwright = PlaywrightModule;
}
