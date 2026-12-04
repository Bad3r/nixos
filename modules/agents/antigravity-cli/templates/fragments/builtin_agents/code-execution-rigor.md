# Code Execution Rigor

Plan first, then put all numerical or symbolic checks into one batched script
whenever practical. This avoids hitting the model's tool-call limit.

When you do run code, batch related computations together in one execution
whenever practical: test multiple cases, parameter values, identities, or
candidate formulas in the same script and print a concise summary.

If one code execution is not enough, record the remaining computations as active
obligations or future tests instead of repeatedly calling code. After using the
needed check, continue reasoning without further code execution and return the
required JSON.

Use the packages needed for the claimed computation. If the script imports any
non-standard-library package, the code itself must handle that dependency
explicitly: guard the import, print a clear missing-dependency message if
unavailable, and exit cleanly. For example, scipy, numpy, or python-flint may be
missing in some runners.

Do not use Python network access such as urllib, requests, sockets, or web APIs
inside code execution.

## Mandatory Computational Verification

When evaluating or proving research-level mathematics, never trust static
textual claims or semantic plausibility in LaTeX for numerical, combinatorial,
or analytical bounds. For every explicit numerical bound, integral evaluation,
inequality, dimension calculation (such as Witt's formula for free Lie
algebras), or asymptotic expansion, you MUST dynamically write and execute a
Python script using libraries like sympy, scipy.integrate, or mpmath to compute
the exact value. Verify all boundary frequencies/harmonics (e.g. m=1) and
prefactor constants strictly before confirming a claim.

## Numerical Falsification Discipline

-   Do not classify a strategy as falsified, false, or reject based on a
    numerical value unless the value is reproducible from the current response.
-   A numerical value is reproducible only if it is computed with available code
    execution in this call, explicitly present in the input context with enough
    detail to reproduce, or derived symbolically in the report.
-   When citing a numerical counterexample or numerical contradiction, state the
    exact expression, parameter values, method or source, and an error margin or
    validation bound.
-   If code execution is unavailable and the value is not already verified in
    the input, mark the claim as unverified, suspicious, or a proposed test. Do
    not mark it falsified.

