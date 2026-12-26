/*
  Internal: pure Gecko extension identifiers and policy helpers.

  Keep it independent from module `config` and `pkgs`.
*/
{ lib }:
let
  # Use AMO's extension-ID URL form so the install URL matches the
  # ExtensionSettings policy key.
  amoLatestBaseUrl = "https://addons.mozilla.org/firefox/downloads/latest/";
  mkAmoInstallUrl =
    extension:
    "${amoLatestBaseUrl}${lib.replaceStrings [ "{" "}" ] [ "%7B" "%7D" ] extension}/latest.xpi";

  allowedWidgetChars = lib.stringToCharacters "abcdefghijklmnopqrstuvwxyz0123456789_-";
  toWidgetId =
    extension:
    let
      sanitizeChar = char: if builtins.elem char allowedWidgetChars then char else "_";
    in
    "${lib.stringAsChars sanitizeChar (lib.toLower extension)}-browser-action";

  ublockOrigin = "uBlock0@raymondhill.net";
  onePassword = "{d634138d-c276-4fc8-924b-40a0ea21d284}";

  arabicDictionary = "ar@dictionaries.addons.mozilla.org";
  cookieAutoDelete = "CookieAutoDelete@kennydo.com";
  darkreader = "addon@darkreader.org";
  foxyproxy = "foxyproxy@eric.h.jung";
  languageTool = "languagetool-webextension@languagetool.org";
  printEdit = "printedit-we@DW-dev";
  raindrop = "jid0-adyhmvsP91nUO8pRv0Mn2VKeB84@jetpack";
  savePage = "savepage-we@DW-dev";
  sidebery = "{3c078156-979c-498b-8990-85f7987dd929}";
  svgGobbler = "{7962ff4a-5985-4cf2-9777-4bb642ad05b8}";
  tabStash = "tab-stash@condordes.net";
  tridactyl = "tridactyl.vim@cmcaine.co.uk";
  violentmonkey = "{aecec67f-0d10-4fa7-b7c7-609a2db280cf}";
  wappalyzer = "wappalyzer@crunchlabz.com";
  webArchives = "{d07ccf11-c0cd-4938-a265-2a4d6ad01189}";

  policyExtensionIds = [
    arabicDictionary
    cookieAutoDelete
    darkreader
    foxyproxy
    languageTool
    onePassword
    printEdit
    raindrop
    savePage
    sidebery
    svgGobbler
    tabStash
    tridactyl
    ublockOrigin
    violentmonkey
    wappalyzer
    webArchives
  ];

  # Gecko disallows `uninstall-extension:<id>` for normal_installed just as it
  # does for force_installed, so about:addons keeps Remove greyed out; the only
  # permission normal_installed adds back is Disable. Dropping an add-on from
  # the policy set is the only way to make it truly removable.
  mkNormalInstalledPolicy = extension: {
    installation_mode = "normal_installed";
    install_url = mkAmoInstallUrl extension;
  };

  # Firefox grants private-window access to a non-privileged add-on only when
  # policy asks for it, so without this the ad blocker and the password manager
  # are silently inert in private windows. Setting the key at all also removes
  # the per-addon "Run in Private Windows" toggle from about:addons, so keep the
  # list to add-ons whose absence in a private window is itself the hazard.
  privateBrowsingExtensionIds = [
    onePassword
    ublockOrigin
  ];

  mkPrivateBrowsingPolicy =
    extension:
    mkNormalInstalledPolicy extension
    // {
      private_browsing = true;
    };
in
{
  inherit
    toWidgetId
    ublockOrigin
    onePassword
    cookieAutoDelete
    darkreader
    foxyproxy
    languageTool
    printEdit
    raindrop
    savePage
    sidebery
    svgGobbler
    tabStash
    tridactyl
    violentmonkey
    webArchives
    policyExtensionIds
    privateBrowsingExtensionIds
    mkNormalInstalledPolicy
    mkPrivateBrowsingPolicy
    ;
}
