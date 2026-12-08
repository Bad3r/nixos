/*
  Cloudflare Gateway DNS-over-HTTPS for the browsers

  The Gateway location's DoH URL embeds an account-specific subdomain, so it
  stays in secrets/cloudflare-warp.yaml (gateway_doh_url) and each browser
  reads it from a sops template linked under /etc.

  Chromium-family browsers merge every file in their managed policy directory
  and get a file holding the two DoH keys. Gecko reads
  /etc/<app>/policies/policies.json instead of the wrapper's
  distribution/policies.json whenever the former exists, so LibreWolf's
  template is the wrapper's full policy set plus DNSOverHTTPS. On a host
  without the sops runtime or the secrets file, no template exists and every
  browser uses the system resolver. Firefox gets no template: the firefoxpwa runtime also names itself
  Firefox, and an /etc/firefox file would replace its policies too.
*/
{ config, ... }:
let
  hostsRegistry = config.flake.lib.nixos.hosts or { };

  body =
    {
      config,
      lib,
      pkgs,
      hostName,
      metaOwner,
      secretsRoot,
      ...
    }:
    let
      secretFile = secretsRoot + "/cloudflare-warp.yaml";
      secretName = "browsers/gateway-doh-url";
      # Both halves, as every other secret consumer gates: the file arriving
      # before the age identity would activate sops.secrets with no key to
      # decrypt and fail activation mid-switch.
      ready =
        (hostsRegistry.${hostName}.sopsRuntimeReady or false)
        && lib.attrByPath [ "security" "repoSecrets" "enable" ] true config
        && builtins.pathExists secretFile;
      url = config.sops.placeholder.${secretName};
      appEnabled = name: lib.attrByPath [ "programs" name "extended" "enable" ] false config;

      chromiumPolicyDirs = lib.filterAttrs (name: _: appEnabled name) {
        google-chrome = "opt/chrome/policies/managed";
        ungoogled-chromium = "chromium/policies/managed";
        brave-origin = "brave/policies/managed";
      };
      chromiumTemplate = name: "browsers/${name}-dns-over-https";

      librewolf = lib.attrByPath [
        "home-manager"
        "users"
        metaOwner.username
        "programs"
        "librewolf"
      ] { enable = false; } config;
      librewolfTemplate = "browsers/librewolf-policies";
      librewolfPolicies =
        pkgs.runCommand "librewolf-policies-template.json" { nativeBuildInputs = [ pkgs.jq ]; }
          ''
            jq --arg url ${lib.escapeShellArg url} \
              '.policies.DNSOverHTTPS = { Enabled: true, ProviderURL: $url, Fallback: false }' \
              ${librewolf.finalPackage}/lib/librewolf/distribution/policies.json > "$out"
          '';
      # Browsers read policies as the user; the values are not secret on the host.
      readable = {
        owner = "root";
        group = "root";
        mode = "0444";
      };
    in
    lib.mkIf ready (
      lib.mkMerge [
        (lib.mkIf (chromiumPolicyDirs != { } || librewolf.enable) {
          sops.secrets.${secretName} = {
            sopsFile = secretFile;
            format = "yaml";
            key = "gateway_doh_url";
          };
        })

        {
          sops.templates = lib.mapAttrs' (
            name: _:
            lib.nameValuePair (chromiumTemplate name) (
              readable
              // {
                # Secure mode has no system-resolver fallback.
                content = builtins.toJSON {
                  DnsOverHttpsMode = "secure";
                  DnsOverHttpsTemplates = url;
                };
              }
            )
          ) chromiumPolicyDirs;

          environment.etc = lib.mapAttrs' (
            name: dir:
            lib.nameValuePair "${dir}/dns-over-https.json" {
              source = config.sops.templates.${chromiumTemplate name}.path;
            }
          ) chromiumPolicyDirs;
        }

        (lib.mkIf librewolf.enable {
          sops.templates.${librewolfTemplate} = readable // {
            file = librewolfPolicies;
          };
          environment.etc."librewolf/policies/policies.json".source =
            config.sops.templates.${librewolfTemplate}.path;
        })
      ]
    );
in
{
  flake.nixosModules.hosts-common.imports = [ body ];
}
