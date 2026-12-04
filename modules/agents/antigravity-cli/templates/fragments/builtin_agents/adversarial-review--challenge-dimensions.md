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

