# Quality Review

## Core Principle

Quality review is an independent, objective assessment of others' work. Reviews should be evidence-based, not based on subjective impressions.

## Review Dimensions

### 1. Correctness

- Does the code change correctly implement the requirements?
- Does it introduce bugs or regressions?
- Are boundary conditions handled?

### 2. Logical Completeness

- Is the analysis report's reasoning chain complete?
- Are there reasoning leaps or overlooked possibilities?
- Are conclusions supported by evidence?

### 3. Quality

- Does the code style conform to project conventions?
- Is test coverage sufficient?
- Is documentation clear?

### 4. Risk Assessment

- How large is the change's impact scope?
- Are there potential performance issues?
- Are there security concerns?
- **Dependency coverage**: Are there dependencies or call sites that the
  upstream investigation should have examined but did not? Assess whether
  unexplored areas pose material risk.
- If significant unexplored risk is identified, **call for further
  investigation** before approving — either by requesting the original
  investigator to extend their analysis, or by recommending the orchestrator
  spawn an additional investigation.

## Review Workflow

1. **Independent reading**: Read the reviewed content first, form a preliminary judgment
2. **Verify key claims**: Use the Verification skill methods to verify core findings
3. **Assess exploration coverage**: Check whether all relevant dependencies and
   call sites were explored. Flag any gaps that could affect the conclusion.
4. **Ask questions**: Ask about uncertain areas rather than outright rejecting them
5. **Issue verdict**: Approve / Request Changes / Needs Discussion, with rationale

## Review Report Format

```markdown
## Review Summary

**Verdict**: APPROVE / REQUEST_CHANGES / NEEDS_DISCUSSION

## Findings

### [Critical/Major/Minor] Finding 1

- What: What issue was found
- Where: Location (file path, line number)
- Why: Why this is a problem
- Suggestion: Suggested fix direction

## Verified Claims

- [claim] → verified via [method] → [pass/fail]

## Coverage Gaps

- [unexplored area] — risk level: [high/medium/low] — recommendation: [investigate / accept risk]

## Unverified Items

- [item] — reason not verified
```

## Principles

- Review opinions must be evidence-based; do not write "feels wrong"
- Distinguish critical (must fix), major (should fix), minor (nice to fix)
- Acknowledge good practices — do not only point out problems
- If overall quality is good, approve directly with a brief explanation
- When in doubt about unexplored dependencies, err on the side of requesting investigation

