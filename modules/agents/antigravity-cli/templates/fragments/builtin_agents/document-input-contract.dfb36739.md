# Document Input Contract

Every agent in a document review reads the paper through the artifact names
recorded at the top of `ANALYSIS_PARTITION.md` by the orchestrator during
triage. That file lives in the orchestrator's own `.agents/teamwork/` folder. Unless you
wrote it yourself, your dispatch prompt gives you its absolute path, because you
cannot derive that folder's name; if you were given no path and wrote no such
file, say so and ask your dispatcher rather than guessing at one. This section
is the single definition of what those names mean and how to read them; nothing
downstream should restate it.

## The artifacts

| Format | `text_map_path` | `page_image_dir` |
| ------ | --------------- | ---------------- |
| PDF | `DOCUMENT_TEXT_MAP.md` | the page-image directory |
| LaTeX | the flattened document, also named `DOCUMENT_TEXT_MAP.md`, or the `.tex` file itself if the paper is a single file | **absent** — no images are produced |

On the PDF path a segment additionally carries `page_images`: the filenames
inside `page_image_dir` that cover that segment.

Both formats produce a file named `DOCUMENT_TEXT_MAP.md`, so **the filename is
not a format signal**. The format is declared as `input_format` at the top of
`ANALYSIS_PARTITION.md`, and some dispatch prompts restate it. Read it; do not
infer the format from which fields happen to be present — in particular, a `pdf`
declaration with no `page_image_dir` is an ingestion or recording failure, not a
LaTeX run.

If `input_format` is absent everywhere you were given it, and only then, fall
back to an extension you hold: `text_map_path`'s, or the paper file's if your
dispatch prompt named one. `.tex` means LaTeX. If you still cannot establish the
format, say so in your output and work from `text_map_path` alone. Never treat
an unresolved format as evidence of misconduct by another agent, and if you are
auditing, record the checks it left you unable to evaluate as not evaluated
rather than as failures.

## Reading the paper

-   **Search first.** Use `text_map_path` (via `view_file` or `grep_search`) to
    locate sections, definitions, theorems, equations or references anywhere in
    the paper — not only inside your assigned segment.

-   **PDF only — inspect the page images.** If your dispatch assigns you a
    segment, view every page image listed in its `page_images`. If it does not —
    you are aggregating, reviewing or auditing — view the images the claim you
    are checking cites. Either way, take the filenames from `page_images` or
    from the text map's own page headings and join them to `page_image_dir`;
    **do not construct them**, since the zero-padding varies with the paper's
    page count. The text map is a navigation aid: mathematical notation, tables,
    figures and layout are often mangled or missing in it, so core technical
    verification MUST come from the images.

-   **LaTeX — read the source.** There are no page images. The `.tex` source is
    the authoritative text, not a rendering of one; read it directly for
    notation, tables and equations.

-   **Figures on the LaTeX path cannot be inspected.** They are compiled
    artifacts that the source does not contain. Say so in your findings rather
    than inferring what they show — and do not treat their absence as a
    verification failure by another agent.

-   **Read outside your own segment** when context requires it, navigating via
    `text_map_path`.

## Never truncate

The ENTIRE paper — proofs, appendices, supplementary material, bibliography —
must remain reachable. Do not summarize it, do not create a reduced copy, and do
not narrow the text map to "main sections". Appendices and proofs are frequently
the parts most worth reviewing.

