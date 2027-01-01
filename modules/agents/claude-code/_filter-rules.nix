# What the local request filter does with Claude Code's traffic, on songbird (home.nix) and in
# CI (_ci.nix). _env.nix already turns telemetry off; this stops a session that ignores it.
{
  hosts = [
    "api.anthropic.com"
    "mcp-proxy.anthropic.com"
    "claude.ai"
    "claude.com"
    "platform.claude.com"
  ];

  # Datadog takes Claude Code's error reports. songbird blocks these names for the whole machine
  # (modules/hosts/songbird/blocked-domains.nix), so only CI filters them here.
  reportHosts = [
    "browser-intake-us5-datadoghq.com"
    "http-intake.logs.us5.datadoghq.com"
  ];

  refusedPaths = [
    "/device_check_token$"
    # Feature flags, requested with the device and session ids. Claude Code keeps its saved flags
    # after a refusal; an empty answer could replace them.
    "^/api/eval(-authed)?(/|$)"
  ];

  # Answered as accepted, because Claude Code stores refused events and sends them again later.
  discardedPaths = [
    "^/api/event_logging(/|$)"
    "^/api/claude_code/metrics(/|$)"
    # Datadog's intake.
    "^/api/v2/(logs|rum)(/|$)"
  ];
}
