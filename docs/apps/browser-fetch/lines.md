# Numbered lines

`browser-fetch --lines` prints a page as numbered lines whose links carry numbers, so an agent can cite a line or follow a link without copying its URL ([renderer](../../../packages/browser-fetch/browser_fetch/lines.py)).
It fetches as [Markdown output](README.md) does, with the same cookie jar and Camoucat fallback.

Fetch the numbered lines with the link table:

```sh
browser-fetch --lines --json https://nixos.org/
```

Verify that the record's `text` starts with `L0:` and that its `links` holds absolute URLs.

## Format

- A line starts with `L<number>:`, counted from 0. Only a line over `SEGMENT_CHARS` of the renderer is split, at a space outside a link marker.
- A link reads `【3†text†host】`, without the host when it is the page's own. Its URL is `links[3]`, and repeated URLs share a number.
- A link without text takes its `aria-label`, `title` or image's `alt`, and is left out when it has none.
- A formula reads as its TeX when the page gives it.
- Navigation, footers and hidden elements are left out.

`--offset` and `--max-chars` cut the text, while `links` keeps the whole page's links.
A document or plain text has numbered lines and an empty `links`.

[kagi-search](../kagi-search/README.md#codex-search) shows Codex its pages through the same renderer and adds its own page references, such as `turn0view0`.
