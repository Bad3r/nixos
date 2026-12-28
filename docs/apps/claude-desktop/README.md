# Claude Desktop

[The app module](../../../modules/apps/claude-desktop.nix) starts the app with two privacy controls that leave its code unchanged.

## Request filter

A local mitmproxy answers four sets of claude.ai paths itself and passes every other request through:

- `device_check_token`, refused, where the web page and the app each post device details.
  The page asks before it collects, so a refusal also stops the collection.
- Everything under `/api/landfill/`, refused, where the app posts crash reports, error reports, and session records.
  The app drops a refused report instead of queueing it.
- `/api/*/rum`, accepted and discarded, where the page sends performance monitoring.
  After a refusal the page would send the same data straight to Datadog for 15 minutes.
- Everything under `/api/event_logging/`, accepted and discarded, where the page sends usage events.

A host block cannot do this, because the paths share their host with chat.

The filter reads claude.ai traffic in clear text, session cookie included, and writes no request log.
Its root certificate is limited to `claude.ai`, its signing key is discarded, and only the app sees it.
Anyone who can read the state folder can impersonate `claude.ai` to the app.

The path match is the weak point: a renamed path passes unnoticed.
Reports sent to other hosts pass too.
Remote sessions may depend on a device check.
Claude Code has [its own filter](../../agents/claude-code/request-filter.md).

### Sign-in fails

The app's proxy rules also keep it from loading the Sift fraud check from `s-cdn.anthropic.com`.
Anthropic may notice the missing data and ask for extra checks.
Set `programs.claude-desktop.extended.requestFilter.blockSift = false`, switch, and restart the app to load it again.

### The app cannot load claude.ai

The app never falls back to a direct connection, so a stopped filter shows as a page that does not load.

```bash
systemctl --user status claude-desktop-filter
journalctl --user -u claude-desktop-filter
```

To replace the certificates, quit the app, stop the service, move `~/.local/state/claude-desktop-filter` to the trash, and start the app again.

## Global Privacy Control

Pages in the app see the browser's opt-out signal.
The claude.ai page skips its device report when the signal is set, unless the server overrides it.
