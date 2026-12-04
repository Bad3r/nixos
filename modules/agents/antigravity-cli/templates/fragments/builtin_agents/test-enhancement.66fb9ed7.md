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

