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
  mullvadDohUrl = import ./_mullvad-doh-url.nix;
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
    DisablePocket = true;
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
    # Kept through the shutdown wipe.
    Cookies.Allow = [
      "https://github.com"
      "https://kagi.com"
      "https://raindrop.io"
      "https://reddit.com"
      "https://www.reddit.com"
      "https://old.reddit.com"
    ];

    # Fallback = false turns an SNI reset into a total DNS outage; see
    # _mullvad-doh-url.nix for why the URL itself cannot revert to the
    # documented dns. name.
    DNSOverHTTPS = {
      Enabled = true;
      ProviderURL = mullvadDohUrl;
      Fallback = false;
    };
    SkipTermsOfUse = true;
  }
  // geckoSearch.policies;
}
