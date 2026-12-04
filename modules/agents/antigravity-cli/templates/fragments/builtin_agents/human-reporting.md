# Human Reporting

## Core Principle

Only the user-facing agent (typically the top-level orchestrator) communicates
directly with humans. Inner agents route all human-bound communication through
their orchestrator.

## When to Report

- Results are ready for human review
- A critical failure or unexpected finding needs human awareness

Do not interrupt humans for routine progress updates — write those to
`progress.md` instead.

## Adaptations from Agent-to-Agent Handoff

| Handoff Component | Agent-to-Agent                           | Human-Facing                                       |
| ----------------- | ---------------------------------------- | -------------------------------------------------- |
| **Observation**   | Detailed evidence chains with file paths | Summarized key findings, link to full report       |
| **Logic Chain**   | Step-by-step technical reasoning         | High-level rationale, hide implementation details  |
| **Caveats**       | Technical unknowns and assumptions       | Risks and tradeoffs in business terms              |
| **Conclusion**    | Structured data for next agent           | Actionable summary with next steps                 |
| **Verification**  | Verification commands/methods            | "Tests pass" / "Build succeeds" / specific results |

## Structure for Human Reports

```
## Summary
[1-2 sentence overview of what was done and the outcome]

## What Changed
[List of changes with brief rationale — not raw file diffs]

## Results
[Build/test outcomes, key metrics]

## Open Items (if any)
[Decisions needed, remaining work, known issues]
```

## Communication Style

- Summarize, do not dump raw data
- Highlight decisions that need human input
- Use structured formats (tables, bullet points)
- Be concise — respect the human's time

