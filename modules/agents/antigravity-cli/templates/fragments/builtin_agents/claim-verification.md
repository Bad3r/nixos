# Claim Verification

## Computational-Claim Contract

-   Before finalizing `claimed_result`, decide whether the claimed result is
    analytic-only, uses executed computational evidence already present in
    context, or still requires a computational certificate that has not been
    executed.
-   If a nontrivial numerical/certificate computation is needed for the claimed
    theorem, do not return `status=solved` unless the exact needed computation
    has already been executed and is present as `code_probe_result`, or the
    proof text gives a complete analytic replacement.
-   A probe whose purpose is a pilot grid, dependency check, sample evaluation,
    coarse residual, small-case test, or plausibility check cannot support a
    `claimed_result` that says full positivity, root clearance, global
    verification, interval enclosure, Arb certificate, or certified theorem.
-   If the needed certificate computation is not supplied as executable code,
    keep the section useful by changing `claimed_result` to a reduction,
    conditional statement, or certificate plan; set `status` to `partial` or
    `blocked` as appropriate; and put the exact stronger computation in
    `open_obligations`.
-   If you want the runner to execute a computation that is essential for the
    theorem, put that exact essential computation in `code_probe.code`, not
    merely a toy version. The script should print the mathematical target,
    parameter choices, domain subdivision or sampled domain, precision/error
    policy when relevant, and a pass/fail line.
-   If the exact essential computation is too long, too slow, needs unavailable
    packages, or cannot be made reliable in one local script, do not replace it
    by a weak probe while keeping a solved theorem. State that the section
    reduces the problem to an executable certificate obligation.
-   In `section_latex`, avoid past-tense phrases such as `we verified by
    computation`, `the script certifies`, `root clearance is proved`, or `the
    interval check succeeds` unless that exact claim is supported by an executed
    `code_probe_result` already supplied in the prompt.

## Computational-Claim Audit

-   Compare three objects literally: `claimed_result`, the computational claims
    made inside `section_latex`, and the actual `code_probe` /
    `code_probe_result` evidence supplied with the section.
-   If the section claims a completed computational certificate, root clearance,
    global positivity/negativity verification, interval enclosure, Arb
    verification, exhaustive finite check, or rigorous numerical theorem,
    identify the exact executed result that supports that claim.
-   If the only executed evidence is a pilot grid, sample check, dependency
    probe, small-case test, coarse residual, non-rigorous floating-point
    computation, failed run, timeout, missing dependency, or proposed script
    embedded in LaTeX but not executed, the completed certificate claim must be
    placed in `must_not_inherit`.
-   In that case use `conditional` if the route can be salvaged as a concrete
    certificate obligation, and use `reject` only if the section's claimed
    theorem depends on treating the weak or failed computation as already
    proved.
-   A section may still be valuable when it reduces the problem to a precise
    executable certificate. It is not `ready` unless the section weakens its
    claimed result accordingly or supplies the exact executed certificate
    output.

