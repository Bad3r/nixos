# Claude Code WebFetch

The `browser-webfetch` plugin of the `nixos-local` marketplace answers every `WebFetch` call with `browser-fetch` ([plugin](../../../modules/agents/claude-code/marketplace/browser-webfetch/hooks/register.ts)).
It runs `/run/current-system/sw/bin/browser-fetch`, so each switch moves it to the current build.
A failed fetch puts its reason in the status line and refuses the call with the built-in tool's failure text, never falling back to it.
Each of `browser-fetch`'s warnings follows the result, or that refusal, as a `[WebFetch warning: …]` note for the model.

## Differences from the built-in

It follows Claude Code's own WebFetch: the haiku prompt, the 100,000-character cap, `offset` paging, and the redirect, HTTP error and binary notes.
It preapproves no site, so every page, Markdown included, goes to haiku with the quote rules the built-in gives sites it does not preapprove.
Binary bodies go to the session's `tool-results` folder, where the built-in saves them; before a session's first event they go to the cache directory.

A same-host redirect is followed even out of a documentation path the built-in preapproves.
It makes no domain safety check against `api.anthropic.com`, and it fetches hostnames without a dot, which the built-in refuses.
An http URL is requested over http, where the built-in upgrades every URL to https, and a same-host redirect from http to https is followed.

## Permission

The plugin answers the call once Claude Code allows it, so WebFetch permission rules, the auto-mode classifier and PreToolUse hooks apply.
A host with a local address always asks the user, who allows it for that call at the addresses the prompt shows.
Where nobody can be asked, the call is refused.

A rule for the exact host, such as `WebFetch(domain:localhost)`, allows it without asking only for a numeric address, `localhost` or a name under `.localhost`.
Any other name at a local address asks despite its rule, since its owner or the local network can move it; broader rules and permission modes never allow a local address.

## Refuse local addresses

The plugin fetches with `--public-only`, which refuses every address that is not public, such as Tailscale's, and any inside the prefix of one of this machine's addresses, global ones included ([network.py](../../../packages/browser-fetch/browser_fetch/network.py)).
A global IPv6 neighbour counts as public when the prefix is known only from a route, as with DHCPv6.

Each hop's host is resolved first, and curl connects only to the addresses that were checked.
Camoucat's namespace then has no route to a local address, no IPv6 and no forwarded loopback port, so page scripts are held to the same rule.
Behind a proxy, which resolves names itself, the fetch is refused.

`--allow-address ADDRESS` takes one local address all the same, for curl alone: Camoucat stays off.
`browser-fetch local-addresses URL` prints the addresses of a URL's host that need it.
