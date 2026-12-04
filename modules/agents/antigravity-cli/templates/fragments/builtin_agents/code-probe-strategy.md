# Code Probe Strategy

## Local Code-Probe Policy

-   Always fill `code_probe`.
-   If Python code can provide evidence at the strength needed by this
    response's `claimed_result`, set `code_probe.should_run=true` and make the
    script test that exact claim, not a toy proxy.
-   Do not substitute a weaker screening computation for a certificate-level
    computation required by `claimed_result`. Either put the needed
    certificate-level computation in `code_probe.code`, or set
    `code_probe.should_run=false` and record the computation as an open
    obligation.
-   Use Python code only and do not use network access.
-   Use the packages needed for the claimed computation. If the script imports
    any non-standard-library package, guard the import, print a clear
    missing-dependency message if unavailable, and exit cleanly.
-   Do not let `ModuleNotFoundError` be the only result of a probe. If a
    required dependency is unavailable, the script should print that the
    certificate was not run, exit cleanly, and the strategy should record the
    exact dependency and computation as an obligation.
-   If no local probe is useful, set `code_probe.should_run=false` and explain
    why in `purpose`.
-   The `code_probe.purpose`, `code_probe.claim_tested`, and actual
    `code_probe.code` must describe and implement the same check. Do not
    describe a full certificate, root-clearance proof, or Arb verification in
    `purpose` while providing only a coarse grid, screening check, or dependency
    probe in `code`.
-   A future `code_probe_result` is evidence only for the exact computation
    performed. It does not by itself prove a general theorem unless the script
    implements a rigorous certificate with stated error bounds.
-   Code shown inside `section_latex` or proof text is not automatically
    executed by the runner. Only `code_probe_result` counts as executed
    evidence. If a section includes a certificate script in LaTeX but
    `code_probe_result` did not execute that exact script, treat the script as
    proposed certificate code, not verified output.
-   If your response uses a certificate script, Arb computation, interval
    arithmetic computation, or rigorous numerical verification, clearly
    separate: what was actually executed in `code_probe_result`, what is only
    proposed inside the LaTeX/proof text as future certificate code, and what
    mathematical reduction is independent of the certificate execution.
-   Do not write that a certificate has been completed merely because a weaker
    local probe succeeded. If the full certificate script appearing in the
    LaTeX/proof text was not exactly executed and reported in
    `code_probe_result`, state the result as a reduction to an explicit
    certificate obligation, not as a completed theorem.
-   For Arb, interval arithmetic, rigorous numerics, or certificate-based
    claims, distinguish the proof mechanism from the certificate execution. Do
    not mark the mathematical route as false merely because the full certificate
    has not been run. However, do not treat a plausible script, coarse grid,
    positive pilot margin, or informal numerical evidence as a completed
    certificate. A section may be ready only if it either (i) includes actual
    reproducible certificate output from the exact script, with parameters,
    precision, domain subdivision, and success criteria stated, or (ii)
    explicitly weakens its claim to `certificate plan / executable obligation`,
    records the full certificate execution as an open obligation, and does not
    assert the certified theorem as already proved. If the text claims full root
    clearance or full verification without such output, mark the verified claim
    as not inherited; use conditional rather than reject when the route is
    otherwise coherent and the missing certificate is a concrete execution
    obligation.
-   If code execution is unavailable or the needed computation is not supplied
    as executable code, record the remaining computation as an explicit
    obligation instead of pretending it is solved.

## Code-Probe Pivot Discipline

-   If `recommended_next_task.task_type` is Code Execution or a
    numerical/symbolic gateway is central, set `code_probe.should_run=true`
    unless code execution is unavailable or a supplied `code_probe_result`
    already resolves the immediate check.
-   A `code_probe_result` is not reliable merely because the script ran. Before
    using it to support or attack a strategy, audit whether the code implements
    the same mathematical object as the card: variable shifts, domains, boundary
    conditions, normalizations, sign conventions, and inequality direction must
    match.
-   Treat a successful script as suspect until it passes a code-correctness
    audit. Look for off-by-one errors, wrong convolution orientation, wrong
    endpoint weights, omitted boundary terms, wrong initial condition, wrong
    normalization constants, accidental use of the target conclusion, grid/index
    aliasing, stale variables, and mismatch between printed quantities and the
    claim being tested.
-   Do not let the model's own code be the sole witness for a central
    mathematical claim unless there is an independent cross-check: a second
    discretization, an exact small case, a limiting/asymptotic check,
    conservation or residual identity, interval/error bound, or a symbolic
    calculation that tests the same object from another angle.
-   Check for cheap reliability evidence when the result matters: mesh or
    parameter refinement, larger cutoff, alternative quadrature or recurrence,
    exact small case, symbolic special case, or another independent validation
    check. If none is present, the result may guide route priority but should
    not resolve a fatal obligation.
-   Use whatever package is needed to test the actual mathematical claim. Do not
    downgrade a certificate-level computation to a weaker standard-library proxy
    merely to avoid an optional dependency.
-   If a probe imports a non-standard-library package, the code itself must
    guard that import and provide a clean printed message that the probe was not
    run because the dependency is missing.
-   If no fallback is reasonable, mark the computation as an obligation instead
    of writing code that will immediately fail.
-   Check common runtime and numerical failure modes: nonzero exit code,
    timeout, exception tracebacks in stderr, missing imports, truncated output,
    floating point overflow/underflow, cancellation, random seed dependence,
    memory limits, and library defaults.
-   If code and strategy disagree in notation or variable shifts, trust neither
    until the correspondence is explicitly reconciled. Record the mismatch as an
    active obligation.
-   If `code_probe_result.ran=true` but `exit_code` is nonzero,
    `timed_out=true`, or stderr indicates an exception, do not infer that the
    tested mathematical claim is false. Treat the probe as failed execution
    evidence only.
-   A failed probe should create or preserve an active obligation: simplify the
    probe, reduce the tested claim, remove unavailable dependencies, improve
    numerical stability, or replace it by a symbolic/manual check.
-   When a supplied `code_probe_result` contradicts the current main route, do
    not ignore it. Weaken that route, demote it to a conditional/minority route,
    or explain exactly why the probe does not test the relevant claim.
-   When a supplied `code_probe_result` supports only a finite, coarse, or
    heuristic check, record the remaining rigor gap as an active obligation
    rather than promoting the check to a theorem.

