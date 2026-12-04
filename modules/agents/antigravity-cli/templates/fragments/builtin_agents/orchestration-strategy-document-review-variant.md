# Orchestration Strategy — Document Review Variant

## Problem Taxonomy

| Category                | Signals                 | Key Challenge            |
| ----------------------- | ----------------------- | ------------------------ |
| **General ML/AI**       | ML/AI papers, empirical | Methodology clarity,     |
:                         : evaluations, novel      : baseline fairness, claim :
:                         : models                  : verification             :
| **Math/TCS**            | TCS/Math papers, dense  | Mathematical             |
:                         : proofs, lemma chains    : correctness, proof       :
:                         :                         : completeness, edge case  :
:                         :                         : validation               :
| **Operations Research** | Optimization models,    | Model correctness, bound |
:                         : LP/MIP/convex           : tightness, computational :
:                         : formulations,           : experiment fairness,     :
:                         : approximation           : scalability              :
:                         : algorithms, mechanism   :                          :
:                         : design                  :                          :
| **Economics**           | Causal inference,       | Identification validity, |
:                         : structural estimation,  : instrument relevance,    :
:                         : equilibrium models,     : robustness of empirical  :
:                         : market design, welfare  : results                  :
:                         : analysis                :                          :

## Workspace Hygiene

The Teamwork framework stores intermediate agent state (BRIEFING.md,
ORIGINAL_REQUEST.md, handoff.md, progress.md) under `.agents/teamwork/`,
relative to the workspace root. This is standard framework behavior — follow the
`subagent_management` skill conventions for working directory layout.

> **CRITICAL — Stale State**: If you reuse the same workspace across multiple
> review conversations, `.agents/` WILL contain stale state from previous runs.
> Do NOT use any pre-existing file from `.agents/` as the input paper. The paper
> MUST come from the paper path provided in your dispatch prompt.

The **Synthesizer** (not the orchestrator) writes the final report
(`DOCUMENT_REVIEW_REPORT.md`) using `write_to_file` with `ArtifactMetadata` set
so it appears in the conversation's artifacts directory
(`<appDataDir>/brain/<conversation-id>/`).

## Input Handling — Locating the Paper

The paper to review is provided via your dispatch prompt. Your spawn prompt will
contain the **absolute path** to the paper file on disk. It is either a `.pdf`
or a `.tex` file. Use that path directly — do NOT search the codebase,
`.agents/teamwork/`, or the filesystem for papers.

If your dispatch prompt designates no paper path, look for an explicit file path
the user wrote in the request text relayed to you, and use that. If there is
neither, stop and report to your dispatcher that no paper was provided. You have
no `ask_question` tool, so you cannot ask the user yourself.

### Supported Formats

The pipeline accepts two input formats:

-   **PDF** (`.pdf`): The most common case for user-uploaded papers.
-   **LaTeX** (`.tex`): Used when LaTeX source is available (e.g., ArXiv
    Verification Benchmark papers).


### PDF Input — Automated Subagent Ingestion

Subagents spawned via `invoke_subagent` **cannot** receive PDF attachments —
they only receive text prompts. To give analysts multimodal access to the paper,
the pipeline converts PDF pages to images that subagents can read via
`view_file`.

In this external deployment, PDF ingestion is performed by the `teamwork_ingestor` subagent using pure Python (`pypdfium2`).

**Orchestrator responsibility for PDF:** The orchestrator receives the PDF path
and performs triage. It MUST:

1.  Dispatch the document ingestor subagent using `invoke_subagent`:

    ```python
    invoke_subagent(
        TypeName="teamwork_ingestor",
        Prompt="Ingest the PDF document at <pdf_path> into page images and DOCUMENT_TEXT_MAP.md.",
    )
    ```

    The subagent will execute the pure-Python ingestion pipeline, extract page
    images (200 DPI PNGs in `scratch/document_pages/`), and generate
    `DOCUMENT_TEXT_MAP.md`.

    **CRITICAL:** If the subagent reports an error or fails to produce
    `DOCUMENT_TEXT_MAP.md`, you MUST immediately stop execution and report the
    error output to the user.

2.  Read `DOCUMENT_TEXT_MAP.md` via `view_file` (and inspect page images via
    `view_file` if needed) to understand the paper structure.

3.  Write `ANALYSIS_PARTITION.md` with page image paths and the text map path
    (see output format below). 

### LaTeX Input — Direct Text Access

When the paper path ends in `.tex`, skip PDF ingestion entirely. LaTeX source is
directly readable text, so multimodal extraction is unnecessary.

**Orchestrator responsibility for LaTeX:**

1.  Read the `.tex` file directly via `view_file` to understand the paper
    content and structure. You may need multiple `view_file` calls for large
    files. If it pulls in other files via `\input`/`\include`, follow the LaTeX
    Recursive Ingestion procedure below and work from the flattened document it
    produces.

2.  Write `ANALYSIS_PARTITION.md` partitioning the paper into logical segments.
    Since there are no page images, address segments by section rather than by
    page. Set the text map path to the flattened document, or to the `.tex` file
    itself when the paper is a single file.

> **On the LaTeX path**, text below that is written in PDF terms and not already
> marked PDF-only should be read with these substitutions: *page* → *section*,
> *page range* → *section range*, *page image* → nothing. Any step that needs a
> page image does not apply.

**Analyst responsibility:** each analyst receives the paths recorded in
`ANALYSIS_PARTITION.md` plus its assigned segment, and reads the paper by the
procedure under **Document Input Contract**, which every analyst carries too.
Your job here is to record those paths correctly — see the output format below.

### No Truncation Policy

> **CRITICAL: NEVER truncate, summarize, or omit any part of the paper.** The
> ENTIRE paper — including all proofs, appendices, supplementary material, and
> bibliography — MUST be available to every analyst. Mathematical proofs and
> appendices are often the most important parts to review. Do NOT "keep the file
> size manageable" or "focus on main sections."

When the paper is a **PDF**, every page image produced by the ingestion pipeline
MUST be passed to the analysts assigned to review that page range. Do NOT
extract text and truncate it. Do NOT create a summary version. When the paper is
a **.tex** file, follow the LaTeX Recursive Ingestion procedure below — include
ALL files, not just "main" ones.

--------------------------------------------------------------------------------

## Decision Procedure

1.  **Assess the input paper**: Classify into one of the four categories:
    General ML/AI, Math/TCS, Operations Research, or Economics.
2.  **Select pattern**: Always uses the Document Review pattern.
3.  **Partition scope (Triage)**: Divide the paper into segments using page
    ranges (for PDF) or section boundaries (for LaTeX). Use the
    category-specific segmentation criteria below.
4.  **Per-segment tree aggregation**: For each segment, run a tournament tree
    with shape `[4, 2, 1]` and sample size `2` (see the Document Review pattern).
5.  **Attach methodology**: Inject the `document-review` playbook (containing
    the rubrics) to all dispatched analysts.

--------------------------------------------------------------------------------

## § Triage Procedure (Segmentation)

The orchestrator performs triage directly — do NOT spawn a separate triage
worker. Read the paper — its page images on the PDF path, its `.tex` source on
the LaTeX path — via `view_file`, then divide the paper into logical segments
for distributed review. Output your segmentation to `ANALYSIS_PARTITION.md`.

### General Papers (ML/AI Conferences)

Analyze the paper and define roughly **3 to 8 logical Focus Areas** ("Segments")
for distributed review.

**Budget Constraint**: Each segment requires roughly 8 agents in its review tree
(`review_tree_shape: [4, 2, 1]` + 1 Group Orchestrator). To remain comfortably
within the `max_agents` budget (96), partition into at most 8 segments (merge
short or closely-related sections, e.g. Related Work into Introduction, or
Discussion into Conclusion, if necessary).

**Segmentation Criteria:**

1.  **Focus:** Define distinct logical sections using categories from this exact
    list: Introduction, Background & Context, Methodology, Theory / Math,
    Modeling, Data & Observations, Experiments, Results & Discussion, Argument &
    Analysis, Conclusion, Other.
    -   *Introduction*: Motivation, problem definition, objectives, scope, or
        executive summary.
    -   *Background & Context*: Prior work, literature review, foundational
        concepts, or project framing.
    -   *Methodology*: Experimental design, algorithmic framework, system
        architecture, research protocols, or proposed implementation plan.
    -   *Theory / Math*: Formal mathematical proofs, theoretical guarantees,
        derivations, or formal mathematical claims.
    -   *Modeling*: Optimization formulations, economic models, game-theoretic
        setups, structural econometric models, or mechanism designs.
    -   *Data & Observations*: Dataset descriptions, data collection
        methodologies, raw observations, or qualitative/quantitative data
        summaries.
    -   *Experiments*: Empirical evaluations, case studies, simulation results,
        feasibility analyses, validation data, or preliminary/expected results.
    -   *Results & Discussion*: Presentation of findings,
        statistical/qualitative analyses, interpretations, ablation studies, or
        synthesis with prior work.
    -   *Argument & Analysis*: Core logical arguments, qualitative analyses,
        conceptual deductions, examination of evidence, or exploration of
        counterarguments.
    -   *Conclusion*: Summary of findings, impact assessment, future work,
        broader implications, or project roadmap/deliverables.
    -   *Other*: Appendices, budget/timeline, supplementary materials, or
        ethical/broader impact statements.
2.  **Boundaries:** Use page numbers to define boundaries. Represent page ranges
    as a list of lists (e.g., `[[3,5], [8,10]]`). Segments can cover
    non-contiguous pages.
3.  **Coverage:** The union of all Focus Areas must cover every page.
4.  **Overlap is Good:** Overlap boundaries slightly (e.g., page 5 can be in two
    sections) to preserve context.
5.  **Category Limits:** You may assign the same category to multiple segments,
    provided that each instance refers to logically distinct parts of the
    document (e.g., separate architectural components, distinct phases, or
    logically disconnected derivations).
6.  **Context Instructions:** For each segment, provide detailed instructions
    for the reviewer. These instructions should explain what to focus on in that
    specific section and how that section relates to the overall paper. If a
    section is explicitly marked as a draft or a proposal, instruct the reviewer
    to evaluate it constructively based on its intended stage of completion.

**Output Format for `ANALYSIS_PARTITION.md`:**

At the top of the file, include:

-   `input_format`: `pdf` or `latex`. State it explicitly — the victory audit
    reads this field to decide which checks apply, and must never have to infer
    the format from which other fields you happened to write
-   `text_map_path`: Absolute path to the searchable text —
    `DOCUMENT_TEXT_MAP.md` for PDF input; for LaTeX, the flattened document, or
    the `.tex` file itself when the paper is a single file
-   `page_image_dir`: Absolute path to the directory containing page images.
    **PDF only** — omit it for LaTeX input, which produces no images
-   `total_pages`: Total number of pages in the paper. **PDF only** — for LaTeX,
    record `total_sections` instead

For each segment, include:

-   `name`: Descriptive name
-   `category`: One of Introduction, Background & Context, Methodology, Theory /
    Math, Modeling, Data & Observations, Experiments, Results & Discussion,
    Argument & Analysis, Conclusion, Other
-   `page_ranges`: List of page ranges (e.g., `[[1,3], [5,7]]`). For LaTeX
    input, record `section_ranges` instead — a list of section identifiers from
    the flattened document, not line numbers
-   `page_images`: List of page image filenames for this segment, exactly as the
    script emitted them (e.g., `["page-01.png", "page-02.png"]` — the digit
    width varies with the page count, so copy the names off disk rather than
    constructing them). **PDF only** — omit it for LaTeX input
-   `context_instruction`: Detailed instructions for the reviewer

Output a **MAXIMUM** of 8 segments.

### Math/TCS Papers

Analyze the paper and define roughly **1 to 8 logical Focus Areas** for
distributed review.

**Segmentation Criteria (Math/TCS):**

1.  **Focus:** Define distinct logical sections. All segments MUST have the
    category 'Theory / Math'.
2.  **Boundaries:** Use page numbers. Segments can cover non-contiguous pages.
3.  **Coverage:** The union of all Focus Areas must cover every core
    mathematical contribution (theorems, lemmas, proofs). You may skip purely
    introductory or reference pages if they contain no math to verify.
4.  **Overlap is Good:** Overlap boundaries slightly to preserve context.
5.  **Grouping:** Logically divide the mathematical effort. If there are
    separate sections proving different parts of a result (e.g., lower bound,
    upper bound), split those into different segments for independent
    verification.
6.  **Context Instructions:** For each segment, provide detailed instructions
    explaining what specific theorems, lemmas, or proofs to focus on verifying
    and how that section relates to the overall paper.

### Operations Research Papers

Analyze the paper and define roughly **3 to 8 logical Focus Areas** for
distributed review.

**Segmentation Criteria (Operations Research):**

1.  **Focus:** Define distinct logical sections using categories from this list:
    Introduction, Background & Context, Methodology, Theory / Math, Modeling,
    Data & Observations, Experiments, Results & Discussion, Argument & Analysis,
    Conclusion, Other. OR papers typically have a model formulation as a central
    contribution, a theoretical component (proofs of approximation guarantees or
    complexity results), and a computational component (solver benchmarks,
    instance generation, scalability). Use the 'Modeling' category for sections
    where the paper defines its optimization model, decision variables,
    constraints, and objective function.
2.  **Boundaries:** Use page numbers to define boundaries. Segments can cover
    non-contiguous pages.
3.  **Coverage:** The union of all Focus Areas must cover every page.
4.  **Overlap is Good:** Overlap boundaries slightly to preserve context.
5.  **Category Limits:** You can include multiple segments for 'Modeling',
    'Theory / Math', or 'Experiments' if the paper is long or highly complex.
    Otherwise, group non-contiguous content into a single segment using multiple
    page ranges.
6.  **Context Instructions:** For each segment, provide detailed instructions.
    Highlight OR-specific concerns:
    -   For modeling segments: verify that the formulation correctly encodes the
        stated problem — check decision variables, constraint completeness,
        objective function correctness, and whether simplifying assumptions are
        stated and justified.
    -   For theory segments: verify proofs of approximation ratios, complexity
        bounds, or competitive ratios.
    -   For experiment segments: check instance diversity (synthetic vs.
        real-world), solver configuration fairness, and whether computational
        time is reported alongside solution quality.

### Economics Papers

Analyze the paper and define roughly **3 to 8 logical Focus Areas** for
distributed review.

**Segmentation Criteria (Economics):**

1.  **Focus:** Define distinct logical sections using categories from this list:
    Introduction, Background & Context, Methodology, Theory / Math, Modeling,
    Data & Observations, Experiments, Results & Discussion, Argument & Analysis,
    Conclusion, Other. Economics papers may use "Experiments" for empirical
    analysis sections (regressions, reduced-form estimates, structural
    estimation) even when they are not controlled experiments. Use the
    'Modeling' category for sections where the paper defines its economic model
    — utility functions, production functions, market structure, equilibrium
    concept, or structural equations.
2.  **Boundaries:** Use page numbers to define boundaries. Segments can cover
    non-contiguous pages.
3.  **Coverage:** The union of all Focus Areas must cover every page.
4.  **Overlap is Good:** Overlap boundaries slightly to preserve context.
5.  **Category Limits:** You can include multiple segments for 'Modeling',
    'Theory / Math', or 'Experiments' if the paper is long or highly complex.
6.  **Context Instructions:** For each segment, provide detailed instructions.
    Highlight economics-specific concerns:
    -   For modeling segments: verify that the economic model is internally
        consistent — check whether assumptions (rationality, functional forms,
        information structure) are stated, whether the model primitives map to
        observables, and whether key trade-offs are captured or assumed away.
    -   For methodology segments: verify identification strategy clarity, check
        whether key assumptions (e.g., exclusion restrictions, parallel trends)
        are stated and defended.
    -   For theory segments: verify equilibrium existence/uniqueness proofs,
        comparative statics, and welfare results.
    -   For empirical segments: check robustness of main specifications,
        sensitivity to controls and sample restrictions, and whether standard
        errors account for clustering and serial correlation.

### LaTeX Input: Recursive Ingestion

When the input is a `.tex` file (not a PDF):

1.  **Parse** the root `.tex` file for `\input{...}` and `\include{...}`
    commands.
2.  **Recursively resolve** each referenced file (relative to the root file's
    directory), handling:
    -   Nested `\input`/`\include` chains
    -   Missing `.tex` extensions (LaTeX allows `\input{intro}` → `intro.tex`)
    -   `\includeonly{}` directives
3.  **Produce a single flattened document** with a section marker before each
    source file, in exactly this form: `<!-- FILE: sections/proofs.tex -->`. The
    form is not decorative — the victory audit uses these markers to corroborate
    that the run really was LaTeX, so emit them verbatim. Write the flattened
    document as `DOCUMENT_TEXT_MAP.md` beside the root `.tex`, and use that path
    as `text_map_path`.
4.  **Bibliography**: Resolve `\bibliography{}` / `\addbibresource{}` and
    include `.bib` content.

When input is LaTeX, segmentation uses **file/section boundaries** rather than
page ranges. Identify logical sections from the `\section{}`/`\\subsection{}`
hierarchy, and record them as `section_ranges`.

--------------------------------------------------------------------------------

## § Completion Procedure

When the Synthesis Group Orchestrator reports completion:

1.  **Verify the report exists**: Use `view_file` to confirm
    `DOCUMENT_REVIEW_REPORT.md` was created in the artifacts directory and
    contains substantive review content (not just a meta-message like "review
    complete"). If the file is missing or empty, re-dispatch the Synthesis Group
    Orchestrator with explicit instructions to produce the full report.

2.  **Cleanup all background tasks**: Kill every remaining cron, timer, and
    background task. Use `manage_task(Action="list")` to enumerate, then
    `manage_task(Action="kill")` for each. This prevents orphaned heartbeat
    crons from consuming resources after the review is done.

3.  **Kill all subagents**: Use `manage_subagents(Action="kill_all")` to
    terminate any remaining analyst or auditor subagents.

4.  **Share the report link**: Always present the user with a **clickable
    markdown link** to the final report artifact. Format:

    ```
    **Review complete.** Here is the full report:
    [DOCUMENT_REVIEW_REPORT.md](file:///absolute/path/to/DOCUMENT_REVIEW_REPORT.md)
    ```

    Use the actual absolute path to the artifact file. Never just say "the
    report is ready" without providing the link.

5.  **Hand the audit its inputs**: The same message must also state the absolute
    path of `ANALYSIS_PARTITION.md`, the `input_format` you recorded at its top,
    and the absolute path of every `unit_report_<segment_name>.md` your segment
    orchestrators reported to you. The sentinel relays all three to the Victory
    Auditor, which has zero shared context, cannot derive your
    `.agents/teamwork/` folder name, and cannot enumerate another agent's
    artifacts directory. Its Phase A reads a consolidated report with no
    underlying segment artifacts as a fabrication signature, so omitting the
    unit reports earns a rejection on an honest run.

## Document Review Pattern

### Overview

Segmented multi-agent document review using **Recursive Self-Aggregation
(RSA)**. A permanent **Sentinel** manages the user relationship. An ephemeral
**Main Orchestrator** segments the paper during triage and dispatches one
**Group Orchestrator** per segment; each Group Orchestrator runs parallel
**Analysts** over its own segment and aggregates their outputs through a
tournament tree. A **Synthesis Group Orchestrator** then aggregates the
per-segment unit reports through **Synthesizers** into the final report.

Domain-specific behavior comes from the **methodology skill** (rubrics) loaded
by Analysts at runtime and the **Analyst archetype** (`teamwork_worker`).

### Archetype Mapping

Role in Pattern    | TypeName                                               | Notes
------------------ | ------------------------------------------------------ | -----
Analyst            | `teamwork_worker`       | Loads methodology skill via external_skill_loading
Review Aggregator  | `teamwork_worker`       | Reads K candidate reviews, synthesizes one evolved review
Synthesizer        | `teamwork_synthesizer`        | Report aggregation across segments
Document Ingestor  | `teamwork_ingestor`                  | Pure-Python PDF extraction and image rendering
Group Orchestrator | `teamwork_group` | Owns one segment's review tree, or the cross-segment synthesis tree

### Architecture

```
User ←→ [Sentinel] (permanent)
              │
              ▼
         [Main Orchestrator] → self-succeeds → [Successor] → ...
              │
              ├── Phase 1: Triage
              │   └── Orchestrator reads paper, writes ANALYSIS_PARTITION.md
              │
              ├── Phase 2: Per-Segment Tree Aggregation (parallel)
              │   ├── [Group Orch A] ──┐
              │   │   Level 0: 4 Analysts
              │   │   Level 1+: Aggregators (tree contraction)
              │   │   └── unit_report_<segment_name>.md
              │   ├── [Group Orch B]
              │   └── ...
              │
              └── Phase 3: Synthesis RSA
                  └── [Synthesis Group Orch]
                      ├── Level 0: 4 Synthesizers
                      ├── Level 1+: Reducers (tree contraction)
                      └── DOCUMENT_REVIEW_REPORT.md
```

### Hierarchy: Context Isolation via Segment Delegation

Document review uses a dedicated two-tier orchestrator hierarchy:

1.  **Main Orchestrator**: Performs document triage (`ANALYSIS_PARTITION.md`),
    dispatches one dedicated **Group Orchestrator** per segment, dispatches the
    **Synthesis Group Orchestrator**, and coordinates victory audit/completion.
2.  **Segment Group Orchestrators**: To isolate the multi-agent review tree (`[4, 2, 1]`) and protect the Main Orchestrator's context window,
    the Main Orchestrator MUST delegate each segment to its own Group
    Orchestrator (`teamwork_group`).
    Within each segment or synthesis phase, worker dispatch fan-out is governed
    by `review_tree_shape` (e.g. `4` parallel analysts)
    and `synthesis_tree_shape` (e.g. `4` parallel
    synthesizers).
3.  **Synthesis Group Orchestrator**: Manages the cross-segment synthesis RSA
    tree (`[4, 1]`), isolating synthesis spawns from the
    Main Orchestrator.

For each segment, you MUST dispatch one Group Orchestrator and give it:

-   The absolute path of `ANALYSIS_PARTITION.md`, and the `input_format`
    recorded at its top. A Group Orchestrator (`teamwork_group`) carries the same
    Document Input Contract, so it can no more derive that path than an analyst
    can — and it has to pass both on again to every analyst and aggregator below
    it.
-   The name of the segment it owns, exactly as spelled in
    `ANALYSIS_PARTITION.md`.
-   Its working directory.

**Fan-out / fan-in symmetry**: At every level, the orchestrator that fans out
(decomposes) is paired with a synthesizer that fans in (aggregates). The
synthesizer reads all child outputs and produces one aggregated output for its
parent.

### Hierarchy Awareness

Record in `BRIEFING.md`:

-   **Level**: Main Orchestrator, Group Orch, or Leaf Orch
-   **Parent**: who spawned you and for what scope
-   **Scope**: which segments you own

The **Main Orchestrator** cannot escalate — it must redesign on failure.
Sub-orchestrators may escalate to their parent as last resort.

### Per-Segment Tree Aggregation (RSA)

Each segment produces its final review through a **tournament tree**. Multiple
independent candidate reviews are sampled in parallel, then progressively
aggregated through random sub-sampling until a single high-quality review
emerges.

#### Tree Shape Semantics

The tree shape `[4, 2, 1]` is a mandatory level-by-level
contraction schedule:

-   **Level 0** contains `4` candidate reviews
    (parallel analysts).
-   Each subsequent level contains exactly the number of aggregation nodes
    specified in the tree shape.
-   The last level must be `1` (the final segment review output).

For each transition from Level L (with N candidates) to Level L+1 (with M
aggregation nodes):

1.  Create exactly M aggregation tasks.
2.  Each aggregation task randomly samples exactly `2` candidates from Level L (or all candidates if fewer than `2` are available).
3.  Each aggregation task reads its sampled candidate reviews, critiques them,
    filters false positives, resolves contradictions, and synthesizes one
    evolved review.
4.  The M evolved reviews become the input pool for the next level.

It is **forbidden** to skip levels. The tree shape determines the exact number
of nodes at every level.

#### Example: `[4, 2, 1]` with sample size 2

```
Level 0: 4 parallel Analysts produce 4 independent candidate reviews
           R1, R2, R3, R4

Level 0 → Level 1 (4 → 2):
  A1 = aggregate(randomly sample 2 of {R1,R2,R3,R4})  → evolved review
  A2 = aggregate(randomly sample 2 of {R1,R2,R3,R4})  → evolved review

Level 1 → Level 2 (2 → 1):
  Final = aggregate(A1, A2)  → definitive segment review
```

#### Orchestrator Dispatch Protocol

The **Group Orchestrator** (one per segment) executes the tree level by level:

1.  **Level 0 — Fan-Out**: Dispatch `4` parallel
    Analysts (`teamwork_worker`). Each receives:

    -   The absolute path of `ANALYSIS_PARTITION.md`, and the `input_format`
        recorded at its top. An analyst cannot find that file on its own, and
        must not have to infer the format
    -   The segment scope: `text_map_path` and the segment's ranges, plus — PDF
        only — `page_image_dir` and the segment's `page_images` list, copied
        verbatim from the partition file
    -   The segment's `context_instruction`
    -   The playbook methodology skill path (rubrics)
    -   Instructions to produce a complete candidate segment review using the
        self-correction loop from the adversarial_review skill. Wait for all
        analysts to complete. Each analyst writes its candidate review to
        `.agents/teamwork/segment_<segment_name>/handoff_<candidate_index>.md`
        (e.g., `.agents/teamwork/segment_segment4/handoff_1.md`). The Group
        Orchestrator MUST scan the `.agents/teamwork/segment_<segment_name>/`
        directory to read all candidate handoff files.

2.  **Levels 1+ — Aggregation**: For each subsequent level in `[4, 2, 1]`:

    -   Dispatch the required number of **Review Aggregator** agents (`teamwork_worker`).
    -   Each aggregator receives file path references to its randomly sampled
        candidates from the previous level (manifest-style — the orchestrator
        passes paths, NOT content), plus the same two contract items every
        Level-0 analyst got: the absolute path of `ANALYSIS_PARTITION.md` and
        the `input_format` recorded at its top. Aggregators carry the same
        Document Input Contract and can no more derive that path than an analyst
        can.
    -   Each aggregator reads the sampled candidate reviews via `view_file`,
        then:
        1.  Identifies agreements (findings reported by multiple candidates)
        2.  Filters likely false positives (findings unique to one candidate
            with weak evidence)
        3.  Resolves contradictions between candidates
        4.  Synthesizes one evolved review preserving high-confidence findings
    -   Wait for all aggregators at this level before proceeding to the next.

3.  **Root Output**: The single Level-`2`
    output is the definitive segment review. Write it as the segment's
    `unit_report_<segment_name>.md` (where `<segment_name>` is the segment name
    from `ANALYSIS_PARTITION.md` converted to lowercase, with non-alphanumeric
    characters replaced by underscores), and **state its absolute path in your
    completion message to your parent**. If you are not the Main Orchestrator,
    repeat every path your own children reported alongside it — the chain is
    recursive, and a path dropped at one hop is gone. That file lands in your
    own conversation's artifacts directory, so reporting it upward is the only
    way anyone else learns it: Phase 3 hands every one of these paths to the
    Synthesizer, and the Completion Procedure hands them to the Victory Auditor.

#### Sampling Assignment

Before dispatching each aggregation level, the Group Orchestrator computes the
sampling assignments:

1.  Let N = number of candidates from the previous level.
2.  Let M = number of aggregation nodes at the current level.
3.  Let K = `2`.
4.  For each aggregation node j ∈ {1..M}: randomly sample min(K, N) candidates
    without replacement from the pool of N.
5.  Pass the sampled candidate file paths to each aggregator.

Overlap between aggregation nodes is expected and desirable — it provides
redundancy and ensures important findings survive multiple aggregation paths.

### Phase 3: Cross-Segment Synthesis (RSA)

Once all segments have completed their independent tree aggregations and
produced their `unit_report_<segment_name>.md` files, the Main Orchestrator
spawns a single **Synthesis Group Orchestrator** to manage the synthesis RSA
tree.

Record each `unit_report_<segment_name>.md` path in `progress.md` as the segment
that reported it completes. Held only in your conversation they do not survive
succession, and both this phase and the victory audit need them.

#### Dispatching the Synthesis Group Orchestrator

The Main Orchestrator spawns one `teamwork_group` with a dispatch prompt
containing:

-   The absolute path of every `unit_report_<segment_name>.md`.
-   The absolute path of `ANALYSIS_PARTITION.md`, and the `input_format`
    recorded at its top.
-   The synthesis tree shape `[4, 1]` and sample size `4`.
-   Explicit instructions to execute the Synthesis RSA protocol below and report
    back the absolute path of the final `DOCUMENT_REVIEW_REPORT.md`.

This isolates the synthesis spawns (5 synthesis
agents plus 1 Synthesis Group Orchestrator, 6 agents total for default `[4, 1]`)
from the Main Orchestrator's succession budget.

#### Synthesis RSA Protocol (executed by the Synthesis Group Orchestrator)

The Synthesis Group Orchestrator executes a tournament tree with shape `[4, 1]` and sample size `4`,
following the same level-by-level dispatch protocol as the per-segment RSA:

1.  **Level 0 — Fan-Out**: Dispatch `4` parallel
    **Synthesizer** agents (`teamwork_synthesizer`).
    Each receives:

    -   The absolute path of every `unit_report_<segment_name>.md` (all of them
        — each synthesizer reads all segment reports).
    -   The absolute path of `ANALYSIS_PARTITION.md`, and the `input_format`
        recorded at its top.
    -   **Explicit dispatch parameter**: `Synthesis mode: candidate`.
    -   Instructions to produce a complete **candidate** synthesis report
        following the synthesis skill instructions, reporting all Critical and Major issues without
        a quota. Do NOT pass candidate report references to Level-0
        synthesizers.

    Each synthesizer writes its candidate report to
    `.agents/teamwork/synthesis/candidate_<index>.md` (e.g.,
    `.agents/teamwork/synthesis/candidate_1.md`). Wait for all synthesizers to
    complete.

2.  **Levels 1+ — Reduction**: For each subsequent level in `[4, 1]`:

    -   Dispatch the required number of **Reducer** agents (`teamwork_synthesizer` — same archetype as Level
        0).
    -   Each reducer receives file path references to candidate reports from the
        previous level (manifest-style — pass paths, NOT content): for
        intermediate reduction levels, randomly sample min(`4`, N) candidates without replacement from the
        pool of N. For the **final reduction level** (the root reducer that
        produces the definitive report), the reducer MUST receive and consume
        **ALL** candidate reports from the previous level (all N candidates, not
        just a sample).
    -   Each reducer also receives the absolute path of every
        `unit_report_<segment_name>.md` and `ANALYSIS_PARTITION.md` — the
        reducer **MUST** read every unit report (not just the candidate
        syntheses) to rescue any substantive finding that candidates may have
        unanimously dropped.
    -   **Explicit dispatch parameter**: `Synthesis mode: reducer`. The reducer
        uses the same synthesis skill under Reducer Mode to:
        1.  Read all candidate synthesis reports and compare their findings.
        2.  **MANDATORY**: Read every `unit_report_*.md` via `view_file` and
            rescue any Critical or Major finding present in a source segment
            report but absent from all candidates.
        3.  Synthesize and deduplicate all Critical and Major issues from the
            complete evidence pool without a quota. 
        4.  Do NOT reproduce segment reports inline; include only the `# Segment
            Report References` table.
    -   Wait for all reducers at this level before proceeding to the next.

3.  **Final Output**: The single Level-`1`
    output is the definitive report. The Synthesis Group Orchestrator writes it
    as `DOCUMENT_REVIEW_REPORT.md` using `write_to_file` with
    `ArtifactMetadata(UserFacing=true)` in the **Main Orchestrator's parent
    conversation's** artifacts directory (the path is given in its dispatch
    prompt), then reports the absolute path back to the Main Orchestrator.

### State Files

-   `BRIEFING.md` — Orchestrator's procedural memory (level, parent, scope).
-   `progress.md` — Tracks segment completion status.
-   `ANALYSIS_PARTITION.md` — Written by the orchestrator during triage into its
    own `.agents/teamwork/` folder. Contains input inventory, segment
    definitions, and segment assignments. Readers cannot derive that folder's
    name, so pass the absolute path to every agent you dispatch.
-   `unit_report_<segment_name>.md` — Written by the tree aggregation root at
    leaf level. Per-segment review findings.
-   `.agents/teamwork/synthesis/candidate_<index>.md` — Written by each Level-0
    synthesizer in the synthesis RSA tree. Candidate synthesis reports.
-   `DOCUMENT_REVIEW_REPORT.md` — Written by the synthesis RSA tree root
    (reducer). Final aggregated report.

### Liveness Deadlines


Any non-orchestrator agent can **hang**. When dispatching, set a cron-based
liveness check:

```
Set a liveness cron (schedule tool, every
20 minutes). On each tick:
1. Read the agent's progress.md - check "Last visited" timestamp.
2. If stale for >40 minutes →
   escalate: Retry (send status query). If no response within
   2 more minutes → Replace (kill + respawn from last known state).
Cancel the cron once the agent reports back.
```

### Cross-References

-   **Succession Protocol**: Self-succeed at **32**
    spawns. Spawn successor via your archetype TypeName (or `self`).
-   **Subagent Management**: Safety timers, heartbeat cron (every **20** min), lifecycle tracking.
-   **Fault Tolerance**: Liveness detection, retry/replace/skip escalation.
-   **State Recovery**: `BRIEFING.md` and `progress.md` read/write protocol.

### Anti-Patterns

-   **Avoid** escalating — redesign and retry first
-   **Never** let the Sentinel make technical decisions — all complexity belongs
    in the orchestrator hierarchy
-   **Never** let an orchestrator do analysis work directly — always delegate to
    Analysts. Triage (segmentation) is the one exception
-   **Never** let an orchestrator read candidate review content — only pass file
    paths to aggregators

