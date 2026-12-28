# Claude Desktop

[The app module](../../../modules/apps/claude-desktop.nix) starts the unmodified app with two privacy controls.

## Device check filter

The web page and the app each post device details to one claude.ai path.
A local mitmproxy answers that path with a refusal and passes every other request through.
The page asks before it collects, so a refusal also stops the collection.
A host block cannot do this, because the path shares its host with chat.

The filter reads claude.ai traffic in clear text, session cookie included, and writes no request log.
Its root certificate is limited to `claude.ai`, its signing key is discarded, and only the app sees it.
Anyone who can read the state folder can impersonate `claude.ai` to the app.

The path match is the weak point: a renamed path passes unnoticed.
Remote sessions may depend on a device check.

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
