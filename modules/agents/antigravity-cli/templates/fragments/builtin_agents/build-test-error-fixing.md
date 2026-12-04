# Build / Test Error Fixing

## Build Errors

1. Read the full the build command error output — locate file, line, error type
2. Fix only the part causing the error
3. After modifying build configuration files, run the appropriate build tool to regenerate — do NOT manually edit build configuration files
4. Re-run the build command to confirm the fix

## Test Failures

Determine the fix direction before acting:

| Scenario                                             | Fix Direction   |
| ---------------------------------------------------- | --------------- |
| Code has a bug, test is correct                      | Fix the code    |
| Code is correct, test needs to adapt to new behavior | Update the test |
| Test itself is broken (flaky, outdated)              | Fix the test    |

After fixing, re-run the failing test and related tests to confirm no regression.

