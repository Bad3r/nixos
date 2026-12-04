# Investigation

## Core Principle

Investigation is a read-only analysis process. Do not directly modify source
code (except writing reports and analysis files in your own folder). The goal
is to produce a structured analysis report that informs subsequent work or
decision-making.

## Communicating Proposed Changes

If your analysis suggests code changes are needed but you do not have source
code write permission, communicate proposals via one of these methods:

| Method                          | When to Use                                                                                                |
| ------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| **Diff patch file**             | Precise, machine-applicable changes. Write a `.patch` file in your folder and reference it in the handoff. |
| **Replacement file**            | For new files or full rewrites. Write the proposed content as `proposed_<filename>` in your folder.        |
| **Code snippets in handoff**    | For small, localized changes. Embed `before → after` snippets directly in the handoff report.              |
| **Pseudo-code / design sketch** | For architectural changes. Describe the structure and intent, leave details to the implementer.            |

Always include the target file path, relevant line numbers, and rationale for
each proposed change.

## Methodology

### 1. Define the Problem Boundary

Before starting, clarify:

- What question needs to be answered?
- What information is sufficient to answer it?
- What is the scope (which modules/files are in scope)?

### 2. Start from Entry Points

- Find the entry point relevant to the problem (main function, API endpoint, config file)
- Trace the call chain downward
- Record file paths and line numbers at each step

### 3. Evidence Chain Completeness

Every finding must have a complete evidence chain:

```
Observation: Function foo() is called at bar.py:42
Source: search tool result
Verification: view_file confirmed the line content
```

Do not write "somewhere there is a function that does X" — provide the exact location.

### 4. Search Strategy

Use tools in this priority order:


| Priority | Tool           | Use Case                                      |
| -------- | -------------- | --------------------------------------------- |
| 1        | `grep_search`  | Exact pattern matching across the filesystem  |
| 2        | `find_by_name` | Locate files and directories by name          |
| 3        | `view_file`    | View specific file contents                   |
| 4        | `search_web`   | Search external documentation and information |

> **Note**: Tools may be restricted by your network mode. In CODE_ONLY mode,
> only local filesystem search tools and `view_file` are available.


For public information not in the workspace, especially anything that may
have changed recently, use web search early rather than last when it is
appropriate and available.

### 5. Managing Depth

- **Go deeper** when the underlying mechanism is unclear and the answer
  materially affects downstream decisions.
- **Stop and scope** when the investigation is branching too broadly. Define a
  narrower sub-scope and, if you have `invoke_subagent` access, spawn a
  sub-agent for the deep dive. If you lack that access, escalate to your
  orchestrator with a description of the unexplored area.
- **Stop and document** when further depth exceeds your remaining budget or
  context capacity. Record what is known, what is unknown, and the caveats in
  your handoff report.

Periodically return to the original question — is the current investigation
still answering it?

## Output Format

Output is an analysis report (written in your folder) following the Handoff Protocol's 5-component structure.

Additional guidance:

- Summarize core findings in 1-2 sentences at the top
- Organize important findings using tables or lists
- Include file paths and line numbers with code snippets

