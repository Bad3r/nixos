# kagi-search

`kagi-search` searches Kagi as the account signed in to [browser-fetch](../browser-fetch/README.md)'s Camoucat profile ([module](../../../modules/apps/kagi-search.nix), [package](../../../packages/kagi-search/default.nix)).
It runs on browser-fetch's own Python modules, taken from browser-fetch's package.
It reads the `kagi_session` cookie from browser-fetch's [cookie jar](../browser-fetch/README.md#the-cookie-jar), the `cookies.sqlite` of the profile under `$XDG_STATE_HOME/browser-fetch/`.

## Sign in

Precondition: a local X display in `DISPLAY`.

1. Open Kagi in browser-fetch's Camoucat:

   ```sh
   browser-fetch login https://kagi.com
   ```

2. Sign in to Kagi in the window, then close every window.

3. Search from a shell:

   ```sh
   kagi-search nixos flakes
   ```

Verify that the output lists numbered hits with URLs.

## Searches

Each search is one request through browser-fetch's curl-impersonate, with the Camoucat fingerprint's headers and browser-fetch's [proxy rules](../browser-fetch/README.md#proxies); Camoucat never starts.
The jar is read and written under browser-fetch's profile lock, and every cookie change in Kagi's response is written back to it as a fetch's is.
No redirect is followed: one to Kagi's sign-in page means the session is gone, one to its challenge is a bot challenge, and any other fails the search with its target.
A search waits up to 25 seconds while a render or a [login](../browser-fetch/README.md#sign-in-to-a-site) holds the profile.
After that it finds no session.

## Claude Code WebSearch

The `kagi-websearch` plugin of the `nixos-local` marketplace answers every `WebSearch` call with `kagi-search` ([plugin](../../../modules/agents/claude-code/marketplace/kagi-websearch/hooks/register.ts)).
Its record matches the built-in tool's: one link list of titles and URLs, then a summary the session's model writes from the hits.
It runs `/run/current-system/sw/bin/kagi-search`, so each switch moves it to the current build.
Allowed domains narrow the Kagi query to `site:` (an `OR` group for several) and blocked ones add `-site:`; the hits are filtered by domain again afterwards.
A `standard` search returns the plugin's `maxResults` hits (10 by default); an `extended` one returns every hit on Kagi's first page, about 25 to 35.
A failed search answers with the built-in tool's own error record (`Web search error: unavailable`) and shows the reason in the status line; it never falls back to the built-in search.
`kagi-search` appends the reason behind every failed search, with a traceback for unexpected errors, to `~/.local/state/kagi-search/kagi-search.log`.
browser-fetch's warnings for a search, such as a cookie change the jar did not take, go to the same log.
Each Home Manager activation checks that the installed Claude Code still carries the strings the plugin copies from the built-in search and passes the plugin's tests ([check](../../../modules/agents/claude-code/_websearch-check.nix)).
A mismatch prints a warning, writes `~/.local/state/kagi-search/claude-code-check.txt`, and keeps a notice in the status line until a later activation passes.

## Codex search

Codex runs its own `web.run` tool with the `standalone_web_search` feature, and `kagi-search-webrun` answers it in place of OpenAI's search service ([feature flags](../../../modules/agents/codex/_features.nix)).
The Codex source, a Bad3r/codex release, carries the patch that sends the commands `kagi-search-webrun` serves to the program named by `CODEX_WEB_RUN_COMMAND`, `/run/current-system/sw/bin/kagi-search-webrun`.
Those commands are `search_query`, `open`, `click`, `find`, `screenshot`, and `time`; `CODEX_WEB_RUN_COMMAND_SERVES`, a comma-separated list, replaces that set.

Codex sends the other commands (`image_query`, `finance`, `weather`, `sports`, `literature_search_query`) to OpenAI's search service and joins both answers into one, the local blocks first.
A call that mixes both kinds fails as a whole when either side fails, as one failed service call does.
Page operations on a ref the service minted, such as `turn0image0`, run locally on the page the service's answer named; Codex passes that page in the request's `refs` field, and the emulator keeps it with its own refs.
A service ref whose answer named no page, such as a `finance` one, goes back to the service.

Search uses Kagi; `open`, `click`, `find`, and `screenshot` fetch pages as [browser-fetch](../browser-fetch/README.md) does, loopback and private addresses included ([fetcher](../../../packages/kagi-search/kagi_search/fetch.py)).
Each fetch carries the cookie jar's cookies for its site, follows browser-fetch's proxy rules, and moves to Camoucat for a bot challenge or a page its scripts build.
A redirect is followed to any host; a session cookie set on the way does not reach the pages after a change of host.
A fetch ends after 100 seconds, or 10 seconds before the call's own 150-second limit, and a body over 32 MiB is refused.

`open`, `click`, and `find` read the first 5 MiB of a larger page.
A line under the page's header then says at which line it was cut off, and that the line total and `find` stop there.
They read a PDF as the text browser-fetch converts it to; a PDF without text, such as a scan, has no readable lines.

Codex sees the service's own wording, failures included; the real reasons go to `~/.local/state/kagi-search/web-run.log`.
The exceptions are a page cut off at 5 MiB and a query the call had no time left to run, which the service has no wording for.
The query's block says it was not run.
It stands first in the output with the names of any queries that found nothing, so the output limit cuts neither.

`screenshot` adds the PDF page as an image after the service's text, rendered by PDFium in a child process that bubblewrap confines, with no network and no files but the Nix store, under memory and time limits ([renderer](../../../packages/kagi-search/kagi_search/pdf.py)).
The image travels in the response's `content` items, which the patch passes to the model.
`CODEX_WEB_RUN_IMAGES=0` in Codex's environment turns the images off, and a screenshot then answers as a failed one.

Reference ids such as `turn0search0` persist per Codex session under `~/.local/state/kagi-search/web-run/`.
A call whose new ids cannot be saved, for example on a full disk, fails as a whole.
The next call can therefore open every search hit and page view an answer names.

The `codex/web-run-contract` flake check fails a Codex update that drops either part of the patch, renames the feature, or changes the tool's description or search schema ([checks](../../../modules/agents/codex/checks.nix)).

## A PDF screenshot answers Failed to fetch

The log names why no image was returned, such as a page number past the last page, a PDF that needs a password, or images turned off:

```sh
grep -E 'no image of|is not accessible' ~/.local/state/kagi-search/web-run.log | tail
```

## No Kagi session in browser-fetch's profile

`kagi-search` exits 3 when the jar holds no `kagi_session` for `kagi.com`, cannot be read, or stays locked by a render or a login past the wait.
If the message says that the profile was busy, close any open login window and try again.
Otherwise sign in as [Sign in](#sign-in) shows.

## Kagi rejected the session

The session expired or was signed out, and Kagi redirected to its sign-in page; `kagi-search` exits 4.
Sign in as [Sign in](#sign-in) shows, then rerun the search.

## Kagi answered with a bot challenge

Kagi sends requests without a valid session to its Cloudflare challenge; `kagi-search` exits 5.
Sign in as [Sign in](#sign-in) shows; a session cookie skips the challenge.

## The jar refused Kagi's cookie change

Kagi answered, but writing its cookie change to browser-fetch's jar failed, for example on a full disk; `kagi-search` exits 6 with the database's error and returns no hits.
The stored session is unchanged, so no new sign-in is needed: fix the cause, then rerun the search.

## No search results kagi-search recognizes

The message ends with the cause.

- `its markup may have changed`: Kagi changed `kagi.com/html/search`.
- `every hit had an unsupported URL or no title`: the page parsed, but no hit had a title and a plain host name.

The parser lives in [page.py](../../../packages/kagi-search/kagi_search/page.py), and its fixtures in [test_page.py](../../../packages/kagi-search/tests/test_page.py).
