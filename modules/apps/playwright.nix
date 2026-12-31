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
    --browser <browser>: Use Playwright's own `chromium`, `firefox` or `webkit`.
    --user-data-dir <directory>: Persist session data in a dedicated profile path.

  Notes:
    * `test` takes its browser from `playwright.config.*`.
    * `--channel chrome` can't work, because Playwright looks for it only in /opt/google/chrome.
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
          pkgs.util-linux
          cfg.package
        ];
        text = ''
          playwright_bin=${lib.getExe cfg.package}
          browser_executable=${browserExecutable}
          use_dedicated_profile=${lib.boolToString cfg.useDedicatedProfile}
          profile_directory=${lib.escapeShellArg cfg.profileDirectory}

          set -euo pipefail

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
              # A short flag's value may follow directly, as in -bfirefox.
              if [[ "$arg" == "$flag" || "$arg" == "$flag="* || ("$flag" == -? && "$arg" == "$flag"*) ]]; then
                return 0
              fi
            done
            return 1
          }

          case "$command_name" in
            open|codegen)
              # Playwright would use this path and profile for any browser, so a call
              # that names one goes without them. --device names one too.
              if ! has_flag "--browser" && ! has_flag "-b" && ! has_flag "--channel" && ! has_flag "--device"; then
                extra_args+=("--browser=chromium")
                export PWTEST_CLI_EXECUTABLE_PATH="$browser_executable"

                if [ "$use_dedicated_profile" = true ]; then
                  if ! has_flag "--user-data-dir"; then
                    profile_dir="''${XDG_CACHE_HOME:-$HOME/.cache}/$profile_directory"
                    mkdir -p "$profile_dir"
                    # Playwright keeps the lock until it exits.
                    exec 9<"$profile_dir"
                    if flock -n 9; then
                      extra_args+=("--user-data-dir=$profile_dir")
                    else
                      echo "playwright: the profile is in use, so this session starts with an empty one" >&2
                    fi
                  fi
                fi
              fi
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
            Whether `open` and `codegen` keep their data in a profile of their own.
            It is used when the call names no browser, device or `--user-data-dir`.
            One session at a time can use it; a second one starts with an empty profile.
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
