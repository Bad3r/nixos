# Document Input Contract

Read the paper via the artifact paths at the
top of `ANALYSIS_PARTITION.md` (absolute path supplied by your dispatcher;
report the missing path rather than guessing if omitted):

-   **Format (`input_format`)**: Both PDF and flattened LaTeX produce
    `DOCUMENT_TEXT_MAP.md`, so **never infer format from filename**. Use
    `input_format` (`pdf` or `latex`); a `pdf` run without `page_image_dir` is
    an ingestion failure, not LaTeX.
-   **PDF**: Use `text_map_path` (`DOCUMENT_TEXT_MAP.md`) to search the whole
    paper, and **inspect exact page images** (`page_image_dir` joined with exact
    filenames from `page_images` or the text map's page headings — never
    construct or guess filenames manually, as zero-padding varies by page count
    and backend) because text extraction mangles math, tables, and figures.
-   **LaTeX**: Read the `.tex` source directly as authoritative (no page images
    exist; state that figures cannot be inspected rather than guessing). When
    `ANALYSIS_PARTITION.md` includes a line-numbered companion file, cite its
    physical line labels.
-   **Never truncate**: Keep proofs, appendices, supplementary material, and
    references reachable, and check outside your assigned segment before
    flagging an undefined symbol or missing proof.

