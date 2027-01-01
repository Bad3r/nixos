# Claude Code Request Filter

[The Claude Code modules](../../../modules/agents/claude-code/home.nix) send Claude Code's traffic through a local mitmproxy, `claude-code-filter`.
The filter stops device checks, feature flag requests, usage events, metrics and error reports, and passes every other request through.

The variables in [`_env.nix`](../../../modules/agents/claude-code/_env.nix) already turn telemetry off.
The filter covers a session that ignores them.

[CI](../../../.github/actions/claude-code/action.yml) runs songbird's launcher and this same unit.

`programs.claude-code.extended.requestFilter.enable = false` turns it off without affecting [the desktop app's filter](../../apps/claude-desktop/README.md).

## What goes through it

The proxy settings reach every session through `settings.json`: the terminal launcher, background agents, and the copy that the desktop app runs.
The filter decrypts traffic to the hosts in `filterService`, model requests and sign-in tokens included, and writes no request log.
Traffic to any other host passes through still encrypted.

Shell commands, MCP servers from the shared registry, and the two web plugins do not trust the filter's certificate, so they start without the proxy settings.
Other plugins and hooks inherit them, and fail to verify those hosts.

Claude Code's own requests ignore a proxy set in the shell.
Shell commands, registry MCP servers and the web plugins get it back in sessions that the `claude` launcher starts.

## What it does not stop

- The opaque `cch` field and the random device ID in model requests.
- Trusted-device enrollment for Remote Control.
- A device check or telemetry under another path or host.

## Requests fail with a refused connection

Claude Code never falls back to a direct connection, Remote Control included.

```bash
systemctl --user status claude-code-filter
journalctl --user -u claude-code-filter
```

## Requests fail with a certificate error

The filter checks its certificate only when it starts, and replaces one with less than 30 days left or made for a different list of hosts.
Sessions that were running during a switch that changed the hosts need a restart.
Restart the filter in case the certificate expired while it ran, then restart the sessions, which may still trust the old one.

```bash
systemctl --user restart claude-code-filter
```

## Requests fail after turning the filter off

A switch that turns the filter off also disconnects running sessions.
Restart them to reconnect.
