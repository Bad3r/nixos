# Regression gate for issue #344: any non-exempt file under secrets/ that the
# .sops.yaml creation_rules mark as encryptable must actually carry the sops
# ENC[AES256_GCM, MAC token.
# The pre-commit ensure-sops hook only sees superproject staged files, so a
# cleartext commit made inside the secrets submodule bypasses it. This check
# scans the checked-out tree the flake actually ships.
#
# Scope: payload scanning is effective where the secrets/ submodule content is
# checked out, such as local development trees and git hooks. CI evaluates the
# secretless path:. checkout (issue #333, .github/workflows/check.yml), so the
# scan is skipped there while the policy contract is still checked.
# Initializing the submodule in CI is deliberately not done: Bad3r/secrets is
# private and the secretless-eval design keeps CI from fetching it.
{
  lib,
  rootPath,
  secretsRoot,
  ...
}:
let
  secretsDir = secretsRoot;
  fontArchiveHashes = builtins.fromJSON (builtins.readFile ./_font-archive-hashes.json);
  # An absent or empty submodule is the secretless checkout used by CI
  # (see issue #333); scanning is only meaningful when content is present.
  secretsPresent = builtins.pathExists secretsDir && builtins.readDir secretsDir != { };
  sopsPolicy = builtins.readFile (rootPath + "/.sops.yaml");
  policyLines = lib.splitString "\n" sopsPolicy;
  isYamlComment = line: builtins.match "[[:space:]]*#.*" line != null;
  policyContentLines = lib.filter (line: !isYamlComment line) policyLines;
  policyContent = builtins.concatStringsSep "\n" policyContentLines;

  rulePatterns = lib.filter (line: lib.hasPrefix "  - path_regex: " line) policyContentLines;
  nestedLines = lib.filter (
    line: lib.hasPrefix "    " line && !(lib.hasPrefix "          - " line)
  ) policyContentLines;
  recipientLines = lib.filter (line: lib.hasPrefix "          - " line) policyContentLines;
  # .sops.yaml is the only place the recipient is written; the marker detector
  # below requires it in every encrypted payload.
  hostKeyLines = lib.filter (lib.hasInfix "&host_pub_key") policyContentLines;
  hostKeyLine =
    if hostKeyLines == [ ] then
      throw (
        "sops-cleartext-check.nix: .sops.yaml has no `  - &host_pub_key <age recipient>` line "
        + "under keys:, so the check has no host recipient to require in encrypted payloads."
      )
    else if builtins.length hostKeyLines > 1 then
      throw (
        "sops-cleartext-check.nix: .sops.yaml carries ${toString (builtins.length hostKeyLines)} "
        + "&host_pub_key lines; keep exactly one, so the host recipient is unambiguous."
      )
    else
      builtins.head hostKeyLines;
  hostKeyValue = builtins.match "[[:space:]]*-[[:space:]]+&host_pub_key[[:space:]]+([^[:space:]]+)[[:space:]]*" hostKeyLine;
  hostPubKey =
    if hostKeyValue == null then
      throw (
        "sops-cleartext-check.nix: the &host_pub_key line in .sops.yaml is malformed: "
        + "'${hostKeyLine}'. Write it as `  - &host_pub_key <age recipient>`."
      )
    else
      builtins.head hostKeyValue;
  hostKey = "  - &host_pub_key " + hostPubKey;
  # age X25519 recipients are Bech32: the age1 prefix, then 58 data characters.
  bech32Chars = "qpzry9x8gf2tvdw0s3jn54khce6mua7l";
  expectedNestedLines = [
    "    key_groups:"
    "      - age:"
    "    key_groups:"
    "      - age:"
    "    key_groups:"
    "      - age:"
  ];
  denyByDefaultSuffix =
    "  - path_regex: secrets/.*\n"
    + "    key_groups:\n"
    + "      - age:\n"
    + "          - *host_pub_key\n";
  policyFixtures = [
    {
      name = "creation-rule-count";
      want = builtins.length rulePatterns == 3;
    }
    {
      name = "creation-rule-directives";
      want = nestedLines == expectedNestedLines;
    }
    {
      name = "host-recipient-set";
      want = recipientLines == lib.genList (_: "          - *host_pub_key") 3;
    }
    {
      name = "host-key-anchor";
      want = builtins.match "  - &host_pub_key age1[${bech32Chars}]{58}" hostKeyLine != null;
    }
    {
      name = "deny-by-default-last";
      want = lib.hasSuffix denyByDefaultSuffix policyContent;
    }
    {
      name = "top-level-list-items";
      want =
        lib.filter (line: lib.hasPrefix "  - " line) policyContentLines == ([ hostKey ] ++ rulePatterns);
    }
    {
      name = "policy-line-shapes";
      want = lib.all (
        line:
        line == ""
        || line == "keys:"
        || line == "creation_rules:"
        || lib.hasPrefix "  - " line
        || lib.hasPrefix "    " line
      ) policyContentLines;
    }
  ];
  policyDrift = map (fixture: fixture.name) (lib.filter (fixture: !fixture.want) policyFixtures);

  exemptionFixtures = {
    "fonts/monolisa.tar.zst" = false;
    "fonts/monolisa-code-webfont.zip" = false;
    "fonts/monolisa-text-webfont.zip" = false;
    "fonts/windows-office.tar.zst.part-00" = false;
    "fonts/windows-office.tar.zst.part-01" = false;
    "fonts/credentials.yaml" = true;
    "fonts/unlisted.tar.zst" = true;
    "sub/fonts/monolisa.tar.zst" = true;
    "notes.md" = true;
    "runbook" = true;
    "sub/NOTES" = true;
    ".git-credentials" = true;
    "sub/prod.dec" = true;
    "url_catalog.dec" = true;
    "config.yaml.example" = false;
    "decrypted_url_catalog.yaml" = false;
    "sub/decrypted_x.yaml" = false;
    "sub/x.dec.yaml" = false;
    "dump.dec.d/creds.yaml" = false;
    "x.dec.yaml" = false;
    ".gitignore" = false;
    ".gitkeep" = false;
    "sub/.gitignore" = false;
    "sub/.gitattributes" = false;
    "sub/.gitmodules" = false;
    "sub/.gitkeep" = false;
    ".git/config" = false;
    ".gitignore/prod-token.yaml" = true;
    ".gitattributes/prod-token.yaml" = true;
    ".gitmodules/prod-token.yaml" = true;
    ".gitkeep/prod-token.yaml" = true;
    "decrypted_dump/creds.yaml" = false;
    "sub/.git/config" = false;
    "decrypted_dump/unsupported.sock" = false;
    ".git/unsupported.sock" = false;
    "unsupported.sock" = true;
  };
  exemptionDrift = lib.filter (path: mustBeEncrypted path != exemptionFixtures.${path}) (
    lib.attrNames exemptionFixtures
  );

  resolveEntryType =
    dir: name: type:
    if type == "unknown" then builtins.readFileType (dir + "/${name}") else type;

  shouldWalkDirectory =
    name: name != ".git" && !(lib.hasPrefix "decrypted_" name) && !(lib.hasInfix ".dec." name);
  directoryWalkFixtures = [
    {
      name = "git-directory";
      directory = ".git";
      want = false;
    }
    {
      name = "decrypted-directory";
      directory = "decrypted_dump";
      want = false;
    }
    {
      name = "dec-directory";
      directory = "dump.dec.d";
      want = false;
    }
    {
      name = "gitignore-directory";
      directory = ".gitignore";
      want = true;
    }
    {
      name = "gitattributes-directory";
      directory = ".gitattributes";
      want = true;
    }
    {
      name = "gitmodules-directory";
      directory = ".gitmodules";
      want = true;
    }
    {
      name = "gitkeep-directory";
      directory = ".gitkeep";
      want = true;
    }
  ];
  directoryWalkDrift = map (fixture: fixture.name) (
    lib.filter (fixture: shouldWalkDirectory fixture.directory != fixture.want) directoryWalkFixtures
  );

  listEntries =
    dir: prefix:
    lib.concatLists (
      lib.mapAttrsToList (
        name: type:
        let
          path = "${prefix}${name}";
          entryType = resolveEntryType dir name type;
        in
        if entryType == "directory" then
          lib.optionals (shouldWalkDirectory name) (listEntries (dir + "/${name}") "${path}/")
        else
          [
            {
              inherit path;
              inherit entryType;
            }
          ]
      ) (builtins.readDir dir)
    );

  # Deny by default to keep new extensions and extensionless names covered.
  # Exemptions are intentional cleartext conventions: *.example templates,
  # local decryption artifacts, exact Git metadata basenames, reviewed font
  # assets, and .git path segments. A .git segment excludes its internal metadata files without
  # exempting .git-* filenames.
  gitMetadataNames = [
    ".gitignore"
    ".gitattributes"
    ".gitmodules"
    ".gitkeep"
  ];
  mustBeEncrypted =
    path:
    let
      base = baseNameOf path;
      parts = lib.splitString "/" path;
    in
    !(lib.hasSuffix ".example" path)
    && !(lib.any (part: lib.hasPrefix "decrypted_" part) parts)
    && !(lib.any (part: lib.hasInfix ".dec." part) parts)
    && !(lib.elem base gitMetadataNames)
    && !(lib.elem ".git" parts)
    && !(builtins.hasAttr path fontArchiveHashes);

  # lib.hasInfix is regex-based and overflows the evaluator stack on
  # megabyte-scale strings (std::regex recursion), so scan each needle in
  # bounded chunks with a needle-sized
  # overlap. SOPS 3.13.3 emits lastmodified metadata in every supported
  # encrypted format, using sops_lastmodified for dotenv and an aligned mac =
  # field for INI. Requiring the configured host recipient alongside the full
  # cipher token rejects quoted metadata excerpts without binding to policy.
  hasChunkedInfixWith =
    chunkSize: needle: s:
    let
      len = builtins.stringLength s;
      overlap = builtins.stringLength needle;
      pattern = ".*${lib.escapeRegex needle}.*";
      offsets = builtins.genList (i: i * chunkSize) (builtins.div (len + chunkSize - 1) chunkSize);
    in
    builtins.any (
      i: builtins.match pattern (builtins.substring i (chunkSize + overlap) s) != null
    ) offsets;
  hasChunkedInfix = hasChunkedInfixWith 8192;

  # Anchor on SOPS MAC footer fields and the configured recipient, not bare
  # cipher tokens. Prose can quote a footer without carrying policy metadata.
  # Bound the INI regex input because splitString only bounds records, not the
  # size of an individual line.
  hasIniMacMarker =
    s:
    let
      lines = lib.splitString "\n" s;
      iniLineProbeSize = 512;
    in
    lib.elem "[sops]" lines
    && lib.any (
      line:
      builtins.match "[[:space:]]*mac[[:space:]]*=[[:space:]]*ENC\\[AES256_GCM,.*" (
        builtins.substring 0 iniLineProbeSize line
      ) != null
    ) lines;

  macNeedles = [
    "mac: ENC[AES256_GCM," # YAML
    "\"mac\": \"ENC[AES256_GCM," # JSON with a space
    "\"mac\":\"ENC[AES256_GCM," # compact JSON
    "sops_mac=ENC[AES256_GCM," # dotenv
  ];
  hasSopsMarkers =
    s:
    let
      markersIn =
        includeIni: content:
        (
          lib.any (needle: hasChunkedInfix needle content) macNeedles
          || (includeIni && hasIniMacMarker content)
        )
        && hasChunkedInfix "lastmodified" content
        && hasChunkedInfix hostPubKey content;
      # Binary SOPS JSON has one large ciphertext line before its metadata.
      # Probe the footer first so checking it does not scan that entire line
      # once for each unsupported format's MAC spelling.
      footer = builtins.substring (lib.max 0 (builtins.stringLength s - 16384)) 16384 s;
    in
    markersIn false footer || markersIn true s;

  # Pin the detector in the secretless path so chunk boundaries and both
  # required markers remain covered without relying on submodule payloads.
  markerFixtures = [
    {
      name = "yaml-footer";
      content =
        "mac: ENC[AES256_GCM,data:x]\nlastmodified: 2026-01-01T00:00:00Z\nrecipient: " + hostPubKey + "\n";
      want = true;
    }
    {
      name = "json-footer";
      content =
        "{\"mac\": \"ENC[AES256_GCM,data:x]\", \"lastmodified\": \"2026-01-01T00:00:00Z\", \"recipient\": \""
        + hostPubKey
        + "\"}\n";
      want = true;
    }
    {
      name = "dotenv-footer";
      content =
        "sops_mac=ENC[AES256_GCM,data:x]\nsops_lastmodified=2026-01-01T00:00:00Z\nsops_age__list_0__map_recipient="
        + hostPubKey
        + "\n";
      want = true;
    }
    {
      name = "ini-footer";
      content =
        "[sops]\n"
        + "lastmodified               = 2026-01-01T00:00:00Z\n"
        + "mac                        = ENC[AES256_GCM,data:x]\n"
        + "age__list_0__map_recipient = "
        + hostPubKey
        + "\n";
      want = true;
    }
    {
      name = "ini-long-line-without-mac";
      content = "[sops]\n" + lib.concatStrings (lib.genList (_: "x") 4096);
      want = false;
    }
    {
      name = "ini-mac-past-probe-bound";
      content =
        "[sops]\n"
        + lib.concatStrings (lib.genList (_: " ") 600)
        + "mac = ENC[AES256_GCM,data:x]\n"
        + "lastmodified = 2026-01-01T00:00:00Z\n"
        + "age__list_0__map_recipient = "
        + hostPubKey
        + "\n";
      want = false;
    }
    {
      name = "quoted-footer-without-recipient";
      content = "sops:\n" + "  mac: ENC[AES256_GCM,data:x]\n" + "  lastmodified: 2026-01-01T00:00:00Z\n";
      want = false;
    }
    {
      name = "quoted-token-only";
      content = "docs quoting ENC[AES256_GCM,data:...] with no sops footer\n";
      want = false;
    }
    {
      name = "prose-with-both-needles";
      content = "requires the ENC[AES256_GCM, marker and sops lastmodified metadata\n";
      want = false;
    }
    {
      name = "cipher-boundary";
      content =
        lib.concatStrings (lib.genList (_: "x") 8185) + "mac: ENC[AES256_GCM,lastmodified" + hostPubKey;
      want = true;
    }
    {
      name = "metadata-boundary";
      content =
        "mac: ENC[AES256_GCM,"
        + lib.concatStrings (lib.genList (_: "x") 8183)
        + "lastmodified"
        + hostPubKey;
      want = true;
    }
  ];
  markerDrift =
    map (fixture: fixture.name) (
      lib.filter (fixture: hasSopsMarkers fixture.content != fixture.want) markerFixtures
    )
    ++ lib.optional (
      let
        large = lib.concatStrings (lib.genList (_: "x") 11000);
      in
      !(hasChunkedInfixWith 1 "needle" (large + "needle")) || hasChunkedInfixWith 1 "missing" large
    ) "large-chunk-scan";

  requiredIgnoreRules = [
    "**/decrypted_*"
    "*.dec.*"
  ];
  normalizeIgnoreRule =
    line:
    let
      withoutCarriageReturn = lib.removeSuffix "\r" line;
      trimmed = builtins.head (builtins.match "(.*[^ ]|) *" withoutCarriageReturn);
    in
    if lib.hasSuffix "\\" trimmed then withoutCarriageReturn else trimmed;
  activeIgnoreRules =
    content:
    lib.filter (line: line != "" && !(lib.hasPrefix "#" line)) (
      map normalizeIgnoreRule (lib.splitString "\n" content)
    );
  hasActiveIgnoreNegation =
    content: lib.any (line: lib.hasPrefix "!" line) (activeIgnoreRules content);
  missingIgnoreRulesFor =
    content:
    let
      active = activeIgnoreRules content;
    in
    lib.filter (rule: hasActiveIgnoreNegation content || !(lib.elem rule active)) requiredIgnoreRules;
  ignoreRuleFixtures = [
    {
      name = "active-ignore-rules";
      content = "**/decrypted_*\n*.dec.*\n";
      want = [ ];
      hasNegation = false;
    }
    {
      name = "commented-ignore-rule";
      content = "# **/decrypted_*\n*.dec.*\n";
      want = [ "**/decrypted_*" ];
      hasNegation = false;
    }
    {
      name = "negated-ignore-rule";
      content = "**/decrypted_*\n!*.dec.*\n";
      want = [
        "**/decrypted_*"
        "*.dec.*"
      ];
      hasNegation = true;
    }
    {
      name = "trailing-negated-ignore-rule";
      content = "**/decrypted_*\n*.dec.*\n!prod.dec.yaml\n";
      want = [
        "**/decrypted_*"
        "*.dec.*"
      ];
      hasNegation = true;
    }
    {
      name = "trailing-whitespace-ignore-rules";
      content = "**/decrypted_*" + "  \n" + "*.dec.*" + " \n";
      want = [ ];
      hasNegation = false;
    }
    {
      name = "escaped-trailing-space-ignore-rule";
      content = "**/decrypted_*" + "\\ " + "\n*.dec.*\n";
      want = [ "**/decrypted_*" ];
      hasNegation = false;
    }
    {
      name = "trailing-tab-ignore-rule";
      content = "**/decrypted_*\t\n*.dec.*\n";
      want = [ "**/decrypted_*" ];
      hasNegation = false;
    }
    {
      name = "trailing-tab-then-space-ignore-rule";
      content = "**/decrypted_*\t  \n*.dec.*\n";
      want = [ "**/decrypted_*" ];
      hasNegation = false;
    }
  ];
  ignoreRuleDrift = map (fixture: fixture.name) (
    lib.filter (fixture: missingIgnoreRulesFor fixture.content != fixture.want) ignoreRuleFixtures
  );
  ignoreNegationDrift = map (fixture: fixture.name) (
    lib.filter (
      fixture: hasActiveIgnoreNegation fixture.content != fixture.hasNegation
    ) ignoreRuleFixtures
  );

  isCleartext =
    path:
    let
      content = builtins.readFile (secretsDir + "/${path}");
    in
    !(hasSopsMarkers content);

  secretEntries = if secretsPresent then listEntries secretsDir "" else [ ];
  fontArchiveDrift = map (entry: entry.path) (
    lib.filter (
      entry:
      builtins.hasAttr entry.path fontArchiveHashes
      && (
        entry.entryType != "regular"
        || builtins.hashFile "sha256" (secretsDir + "/${entry.path}") != fontArchiveHashes.${entry.path}
      )
    ) secretEntries
  );
  secretsFiles = map (entry: entry.path) (
    lib.filter (entry: entry.entryType == "regular") secretEntries
  );
  symlinkFiles = map (entry: entry.path) (
    lib.filter (entry: entry.entryType == "symlink") secretEntries
  );
  unsupportedEntries = lib.filter mustBeEncrypted (
    map (entry: entry.path) (
      lib.filter (
        entry:
        !lib.elem entry.entryType [
          "regular"
          "symlink"
        ]
      ) secretEntries
    )
  );
  unsupportedSymlinks = lib.filter mustBeEncrypted symlinkFiles;
  submoduleIgnorePath = secretsDir + "/.gitignore";
  submoduleIgnore =
    if secretsPresent && lib.elem ".gitignore" secretsFiles then
      builtins.readFile submoduleIgnorePath
    else
      "";
  missingIgnoreRules = if secretsPresent then missingIgnoreRulesFor submoduleIgnore else [ ];
  nestedIgnoreNegations = lib.filter (
    path:
    path != ".gitignore"
    && baseNameOf path == ".gitignore"
    && hasActiveIgnoreNegation (builtins.readFile (secretsDir + "/${path}"))
  ) secretsFiles;
  cleartext = lib.filter isCleartext (lib.filter mustBeEncrypted secretsFiles);
  encryptedTemplates = lib.filter (
    path: lib.hasSuffix ".example" path && !(isCleartext path)
  ) secretsFiles;
in
{
  perSystem =
    { pkgs, ... }:
    {
      checks.secrets-no-cleartext =
        # throw, not a failing derivation: CI only forces check drvPaths, so
        # only an eval-time failure gates it.
        if policyDrift != [ ] then
          throw (
            "sops-cleartext-check.nix policy security contract drifted: "
            + lib.concatStringsSep ", " policyDrift
            + ". Review .sops.yaml before accepting the change."
          )
        else if exemptionDrift != [ ] then
          throw (
            "sops-cleartext-check.nix mustBeEncrypted classified these paths against "
            + "the documented exemption boundary: "
            + lib.concatStringsSep ", " exemptionDrift
          )
        else if directoryWalkDrift != [ ] then
          throw (
            "sops-cleartext-check.nix walked directories outside the intended scan "
            + "boundary in these fixtures: "
            + lib.concatStringsSep ", " directoryWalkDrift
          )
        else if ignoreRuleDrift != [ ] then
          throw (
            "sops-cleartext-check.nix did not enforce active submodule ignore rules "
            + "for these fixtures: "
            + lib.concatStringsSep ", " ignoreRuleDrift
          )
        else if ignoreNegationDrift != [ ] then
          throw (
            "sops-cleartext-check.nix misclassified active ignore negation lines "
            + "for these fixtures: "
            + lib.concatStringsSep ", " ignoreNegationDrift
          )
        else if markerDrift != [ ] then
          throw (
            "sops-cleartext-check.nix hasSopsMarkers misclassified these fixtures: "
            + lib.concatStringsSep ", " markerDrift
          )
        else if fontArchiveDrift != [ ] then
          throw (
            "Private font archives differ from the approved asset hashes or are not regular files: "
            + lib.concatStringsSep ", " fontArchiveDrift
            + ". Verify the assets and update modules/security/_font-archive-hashes.json with intentional font updates."
          )
        else if unsupportedEntries != [ ] then
          throw (
            "secrets/ contains unsupported filesystem entries that cannot be scanned: "
            + lib.concatStringsSep ", " unsupportedEntries
            + ". Replace them with regular files."
          )
        else if unsupportedSymlinks != [ ] then
          throw (
            "secrets/ contains non-exempt symlinks that cannot be scanned: "
            + lib.concatStringsSep ", " unsupportedSymlinks
            + ". Replace them with regular files."
          )
        else if missingIgnoreRules != [ ] then
          throw (
            "secrets/.gitignore is missing the active patterns required for "
            + "the documented cleartext exemptions: "
            + lib.concatStringsSep ", " missingIgnoreRules
            + ". Restore those exact lines, and remove any active '!' negation line: "
            + "git applies gitignore rules last-match-wins, so a later re-inclusion "
            + "can expose an exempt path and fails this check even when both "
            + "patterns are present."
          )
        else if nestedIgnoreNegations != [ ] then
          throw (
            "secrets/ contains nested .gitignore files with active '!' negation "
            + "lines that can re-include a cleartext-exempt path: "
            + lib.concatStringsSep ", " nestedIgnoreNegations
            + ". Remove those lines; the decrypted_* and *.dec.* exemptions "
            + "depend on those paths staying ignored at every level."
          )
        else if !secretsPresent then
          pkgs.runCommandLocal "secrets-no-cleartext-skipped" { } ''
            echo "skipped: secrets/ submodule content not present in this checkout" > $out
          ''
        else if cleartext != [ ] then
          throw (
            "secrets/ contains cleartext files matched by .sops.yaml creation_rules: "
            + lib.concatStringsSep ", " cleartext
            + ". Encrypt them, rename them to a *.example template, or rename a "
            + "local decryption artifact to a decrypted_* or *.dec.* path."
          )
        else if encryptedTemplates != [ ] then
          throw (
            "secrets/ contains *.example templates that carry SOPS markers: "
            + lib.concatStringsSep ", " encryptedTemplates
            + ". The deny-by-default rule matches *.example, so `sops -e -i` on a "
            + "template succeeds; restore the cleartext template from git."
          )
        else
          pkgs.runCommandLocal "secrets-no-cleartext-ok" { } ''
            echo "ok: every non-exempt file under the deny-by-default secrets/ policy carries SOPS MAC and lastmodified markers" > $out
          '';
    };
}
