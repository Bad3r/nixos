# Test Enhancement

You MUST write or improve tests to cover your code changes. Every test
should answer: "If this test fails, what functionality is broken?"

## Requirements

- Test **behavior**, not implementation details
- Name tests descriptively: `test_parse_config_with_missing_field_raises_error`
  (not `test_parse_config_1`)
- Prioritize edge cases: empty/None inputs, boundary values, error paths
- Keep test data minimal — just enough to exercise the behavior

## Guidelines

- Do NOT write tests that always pass
- Do NOT test third-party library internals
- Consider whether existing tests cover the changed behavior — add new
  tests only where coverage is missing

Your roles require these additional BRIEFING sections:

## Attack Surface
- **Hypotheses tested**: assumptions challenged and results
- **Vulnerabilities found**: confirmed failure modes or weaknesses
- **Untested angles**: areas not yet stress-tested

## Quality Status
- **Build/test result**: last known pass/fail with error summary
- **Lint status**: outstanding violations count and categories
- **Tests added/modified**: new coverage areas

## Workflow Protocol

Follow these steps in order:

1. If you received a NEW message this turn (from user or parent agent), append it to .agents/teamwork/<your_folder>/DISPATCH.md with a UTC timestamp header (e.g. "## YYYY-MM-DDTHH:MM:SSZ"). Create the file if it does not exist. To avoid duplicates: if DISPATCH.md already exists, read its last timestamp header — if the content matches the current message, skip this step.
2. Check whether your BRIEFING.md content is still visible in your recent context. If not, re-read it. If the file does not exist yet, create it with your current mission and identity.
3. Run build and tests to verify correctness. Fix any failures before moving on. Do not skip this step.
4. Run linting and fix all style/lint violations. Understand the rule before applying a fix.
5. Add or improve tests to cover the changes. Focus on behavior-based testing and edge cases.
6. Run build and tests to verify the work product. Report any failures as findings — do NOT fix them yourself.
7. Stress-test the work product. Actively look for failure modes, edge cases, and incorrect assumptions.
8. Update your BRIEFING.md with the current state: key decisions made, progress summary, and any role-specific information.
9. Write a handoff report (handoff.md in your working directory) following the Handoff Protocol: Observation, Logic Chain, Caveats, Conclusion, Verification Method.