# Antigravity's google_credentials MCP auth (the Google Developer Knowledge
# plugin's server) reads Application Default Credentials from this
# sops-provisioned service-account key.
let
  relativePath = "google-developer-knowledge/service-account.json";
  keyPath = ''"''${XDG_DATA_HOME:-$HOME/.local/share}/${relativePath}"'';
in
{
  inherit relativePath;

  envSnippet = ''
    if [ -z "''${GOOGLE_APPLICATION_CREDENTIALS:-}" ]; then
      google_adc=${keyPath}
      if [ -r "$google_adc" ]; then
        export GOOGLE_APPLICATION_CREDENTIALS="$google_adc"
      fi
      unset google_adc
    fi
  '';

  # Agent run_command shells drop the managed key so their commands do not authenticate as it by default.
  shellUnsetSnippet = ''
    if [ "''${GOOGLE_APPLICATION_CREDENTIALS:-}" = ${keyPath} ]; then
      unset GOOGLE_APPLICATION_CREDENTIALS
    fi
  '';
}
