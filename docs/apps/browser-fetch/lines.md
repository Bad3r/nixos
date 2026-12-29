# Numbered lines

`browser-fetch --lines` prints a page as numbered lines whose links carry numbers, so an agent can cite a line or follow a link without copying its URL ([renderer](../../../packages/browser-fetch/browser_fetch/lines.py)).
It fetches as [Markdown output](README.md) does, with the same cookie jar and Camoucat fallback.

Fetch the numbered lines with the link table:

```sh
browser-fetch --lines --json https://nixos.org/
```

Verify that the record's `text` starts with `L0:` and that its `links` holds absolute URLs.

## Format

- A line starts with `L<number>:`, counted from 0. Only a line over `SEGMENT_CHARS` of the renderer is split, at a space outside a link marker, or before a marker when it has no such space.
- A link is a marker between U+3010 and U+3011 that holds its number, text and host, separated by U+2020. The host is left out when it is the page's own.
- Link number 3 has the URL `links[3]`, and repeated URLs share a number. Link text over `LINK_CHARS` goes on after its marker.
- Page text that already looks like a marker starts with U+3016 instead.
- A link without text takes its `aria-label`, `title` or image's `alt`, and is left out when it has none.
- A formula reads as its TeX when the page gives it.
- Navigation, footers and elements marked hidden are left out, except hidden paragraphs, list items and table parts.

`--offset` and `--max-chars` cut the text, while `links` keeps the whole page's links.
A document or plain text has numbered lines and an empty `links`.

[kagi-search](../kagi-search/README.md#codex-search) shows Codex its pages through the same renderer and adds its own page references, such as `turn0view0`.
