/*
  Internal: shared Gecko-browser enterprise policies
  Description: Non-default LibreWolf distribution policies applied to
    Firefox and LibreWolf.

  Source:
    https://codeberg.org/librewolf/settings/src/branch/master/distribution/policies.json

  Notes:
    * Includes only upstream policy entries that set a non-default value.
    * Omits LibreWolf's inert localhost WebsiteFilter sentinel.
    * Omits NoDefaultBookmarks because it disables the same defaultBookmarks
      feature used by browser.bookmarks.file imports.
*/

_:
let
  geckoSearch = import ./_gecko-search.nix { };
in
{
  policies = {
    AppUpdateURL = "https://localhost";
    DisableAppUpdate = true;
    OverrideFirstRunPage = "";
    OverridePostUpdatePage = "";
    DisableSystemAddonUpdate = true;
    DisableFirefoxStudies = true;
    DisableTelemetry = true;
    DisableFeedbackCommands = true;
    ExtensionSettings = {
      "*" = {
        blocked_install_message = "Extensions are managed through Nix and cannot be installed from the browser.";
        installation_mode = "allowed";
        allowed_types = [
          "dictionary"
          "extension"
          "sitepermission"
          "theme"
        ];
      };
    };

    EnableTrackingProtection = {
      Value = true;
      Category = "strict";
      BaselineExceptions = true;
      ConvenienceExceptions = false;
    };
    # Kept through the shutdown wipe. Firefox deprecates this use of Allow in
    # favor of SanitizeOnShutdown.Exceptions, but that policy and
    # ClearOnShutdown also turn the wipe on, and the firefoxpwa runtime reads
    # these policies too (see modules/hosts/common/browser-gateway-doh.nix).
    Cookies.Allow = [
      "https://github.com"
      "https://kagi.com"
      "https://raindrop.io"
    ];

    # DNSOverHTTPS comes from modules/hosts/common/browser-gateway-doh.nix.
    SkipTermsOfUse = true;
  }
  // geckoSearch.policies;
}
