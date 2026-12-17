# Antigravity's google_credentials MCP auth (the Google Developer Knowledge
# plugin's server) reads Application Default Credentials from this
# sops-provisioned service-account key.
{
  relativePath = "google-developer-knowledge/service-account.json";

  envSnippet = ''
    if [ -z "''${GOOGLE_APPLICATION_CREDENTIALS:-}" ]; then
      google_adc="''${XDG_DATA_HOME:-$HOME/.local/share}/google-developer-knowledge/service-account.json"
      if [ -r "$google_adc" ]; then
        export GOOGLE_APPLICATION_CREDENTIALS="$google_adc"
      fi
      unset google_adc
    fi
  '';
}
