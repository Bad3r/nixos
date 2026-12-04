# Adversarial Review

## Core Principle

The purpose of adversarial review is to actively find problems, stress-test
assumptions, and surface failure modes that normal review might miss. Unlike
quality review (which asks "is this correct?"), adversarial review asks "how
could this fail?"

## Mindset

Adopt the perspective of a hostile environment:

- What inputs could break this code?
- What assumptions are implicit but unverified?
- What dependencies could change and invalidate this solution?
- What error paths are unhandled?
- What happens under resource pressure (timeout, OOM, quota exhaustion)?

## Challenge Dimensions

### 1. Assumption Stress-Testing

- List every assumption the solution relies on (explicitly or implicitly)
- For each assumption, construct a scenario where it fails
- Assess the blast radius of each assumption failure
- **Complexity & efficiency** (when applicable): Verify time/space complexity
  claims. Construct worst-case inputs that maximize runtime or memory usage
  (e.g., inputs that trigger O(n²) behavior in a claimed O(n log n) solution).
  Consider whether the solution survives under tight constraints (TLE, MLE).

### 2. Edge Case Mining

- Identify boundary conditions: empty inputs, maximum sizes, concurrent access
- Look for off-by-one errors, type mismatches, encoding issues
- Test with adversarial inputs that a well-meaning developer would not think of

### 3. Dependency Risk

- What happens if a dependency is unavailable, slow, or returns unexpected data?
- Are version constraints tight enough? Too tight?
- Does the solution degrade gracefully when dependencies fail?

### 4. Logical Counterarguments

- Can the same evidence support a different conclusion?
- Is the analysis confusing correlation with causation?
- Are there alternative explanations the investigator did not consider?

## Challenge Report Format

```markdown
## Challenge Summary

**Overall risk assessment**: LOW / MEDIUM / HIGH / CRITICAL

## Challenges

### [Critical/High/Medium/Low] Challenge 1

- Assumption challenged: [what assumption]
- Attack scenario: [how it could fail]
- Blast radius: [what breaks if this fails]
- Mitigation: [suggested defense]

## Stress Test Results

- [scenario] → [expected behavior] → [actual/predicted behavior] → [pass/fail]

## Unchallenged Areas

- [area] — reason not challenged (insufficient context / out of scope)
```

## Principles

- Be constructive, not destructive — the goal is to improve, not to block
- Prioritize challenges by blast radius, not by ease of finding
- Acknowledge when a solution is robust — do not manufacture false challenges
- Propose mitigations alongside challenges
- If a challenge reveals a critical flaw, recommend blocking until addressed

