# Subagent Dispatch Templates

## Absolute Prohibition

When writing the `Prompt` argument for `invoke_subagent`, you MUST NEVER
include:

-   "Output Format" sections or headers
-   JSON field lists, schema definitions, or key enumerations
-   Instructions about what keys, fields, or structure the subagent should
    output
-   Instructions telling the subagent to "return JSON with the following fields"

The subagent's **system prompt already contains its complete output
specification**. Your prompt must contain ONLY: context file paths, iteration
metadata, and a task description. If you add output format instructions, they
will conflict with the subagent's built-in schema and produce malformed output.

## Template Conventions

1.  For each subagent type listed below, use the corresponding template
    **exactly**. Do NOT add extra instructions, guidance paragraphs, or format
    requirements beyond what the template specifies.
2.  Subagents MUST write all working files (Python scripts, scratch data, logs)
    inside their own `Working directory`, never in the project root.
3.  All content fields (problem statements, strategy cards, LaTeX documents,
    falser reports, gate verdicts) are passed as **absolute file paths**. The
    orchestrator writes context to a file and passes the path in the
    `{..._path}` placeholder. The subagent reads each file with `view_file`.
    **Inline exceptions**: `{iteration}`, `{exploration_round}`, `{section_id}`,
    `{section_description}`, `{subproblem_index}`, `{total_subproblems}`,
    `{subproblem_title}`, `{subproblem_task}`, `{max_subproblems}` are passed
    as literal values. Fields already using file paths
    (`{candidate_refs_json}`) remain unchanged.
4.  Every dispatch prompt implicitly ends with the **Output Convention**:
    _"Ensure all backslashes in LaTeX strings are double-escaped for valid JSON.
    In JSON text fields that hold prose (summaries, statements, objections,
    rationales), write every mathematical expression inline as `$...$`; fields
    that hold LaTeX source (proofs, sections, skeletons, documents) keep their
    usual LaTeX math delimiters. Write `{output_file}` to your working directory
    using `write_to_file` and report back with its absolute path when done."_ —
    do NOT repeat this in each template; just specify `Output: filename.json`.

## How to Read These Templates

To assemble a full dispatch prompt, follow this order. Each step maps to a
section in this document:

| Step | What to include | Where to find it |
|------|----------------|-------------------|
| 1 | **Shared Header** | § Shared Header below — prepend to every prompt |
| 2 | **Context Blocks** | § Reusable Context Blocks — append blocks listed in the archetype's `Context:` line (joined by `+`) |
| 3 | **Extra fields** | Listed under `Extra:` in each archetype (fill `{...}` placeholders; omit `[CONDITIONAL: if ...]` lines whose condition is not met) |
| 4 | **Read instruction** | Append: `Read each file path above with view_file before starting your task.` |
| 5 | **Task** | Listed under `Task:` in each archetype — **fixed text**, copy verbatim |
| 6 | **Output Convention** | See convention 4 above — implicitly appended, use the filename from `Output:` |


--------------------------------------------------------------------------------

