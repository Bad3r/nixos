# Numbered lines

`browser-fetch --lines` prints a page as numbered lines whose links carry numbers, so an agent can cite a line or follow a link without copying its URL ([renderer](../../../packages/browser-fetch/browser_fetch/lines.py)).
It fetches as [Markdown output](README.md) does, with the same cookie jar and Camoucat fallback.

Fetch the numbered lines with the link table:

```sh
browser-fetch --lines --json https://nixos.org/
```

Verify that the record's `text` starts with `L0:` and that its `links` holds absolute URLs.

A link's number is its index in `links`, so link 3 has the URL `links[3]`.
`links` covers the whole page, also when `--offset` and `--max-chars` cut the text.
What a marker looks like, where long lines are split and what is left out is in the renderer.

[kagi-search](../kagi-search/README.md#codex-search) shows Codex its pages through the same renderer and adds its own page references, such as `turn0view0`.
