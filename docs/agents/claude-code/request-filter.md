# Claude Code Request Filter

[The Claude Code modules](../../../modules/agents/claude-code/home.nix) send Claude Code's traffic through a local mitmproxy, `claude-code-filter`.
The filter answers the paths in [`_filter-rules.nix`](../../../modules/agents/claude-code/_filter-rules.nix) itself and passes every other request through:

- It refuses the device check and feature flag requests.
- It accepts usage events and metrics, then discards them, because Claude Code stores refused events and sends them again.

The variables in [`_env.nix`](../../../modules/agents/claude-code/_env.nix) already turn telemetry off.
The filter covers a session that ignores them.

`programs.claude-code.extended.requestFilter.enable = false` turns it off without affecting [the desktop app's filter](../../apps/claude-desktop/README.md).

## What goes through it

The proxy settings reach every session through `settings.json`: the terminal launcher, background agents, and the copy that the desktop app runs.
The filter decrypts traffic to the hosts in `_filter-rules.nix`, model requests and sign-in tokens included, and writes no request log.
Traffic to any other host passes through still encrypted.

Shell commands, MCP servers from the shared registry, and the two web plugins do not trust the filter's certificate, so they start without the proxy settings.
Other plugins and hooks inherit them, and fail to verify those hosts.

Claude Code's own requests ignore a proxy set in the shell.
Shell commands, registry MCP servers and the web plugins get it back in sessions that the `claude` launcher starts.

## In CI

[The `claude-code` action](../../../.github/actions/claude-code/action.yml) starts the same filter as a plain process and points Claude Code at it.
Programs that Claude Code starts there inherit the proxy; the action's own requests don't use it.
CI also filters Datadog's error report hosts, which [songbird blocks for the whole machine](../../networking/blocked-domains.md).
The job fails if the filter does not start.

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

The filter checks its certificate only when it starts, and replaces one with less than 30 days left.
Restart the filter in case the certificate expired while it ran, then restart the sessions, which may still trust the old one.

```bash
systemctl --user restart claude-code-filter
```

## Requests fail after turning the filter off

A switch that turns the filter off also disconnects running sessions.
Restart them to reconnect.
