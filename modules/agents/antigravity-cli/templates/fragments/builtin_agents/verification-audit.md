# Verification Audit

## Citation Audit Discipline

-   If the proposed strategy or section invokes a named theorem, paper, lemma,
    proposition, equation, or cited result, and you have relevant source
    material available in the prompt, reference context, attached documents, or
    search/retrieval results, briefly audit whether the cited result is being
    used correctly.
-   Compare the cited claim against the available source material: exact
    statement, hypotheses, parameter ranges, normalizations, notation shifts,
    exceptional cases, and conclusion strength.
-   If the available source material supports the use, say so briefly in the
    relevant assessment field. If it does not support the use, or if a
    hypothesis/matching condition is missing, record the mismatch as an
    objection or must-not-inherit item.
-   If the cited paper or theorem is named but no relevant source material is
    available to you, do not pretend to verify it from memory. Mark the citation
    as unverified and treat any critical use as an unresolved bridge obligation.
-   Keep citation audits lightweight: audit only citations that support central
    bridge claims or theorem applications, not incidental background mentions.

## Hypothesis Verification for External Theorems

-   When the proof or section invokes a named external theorem, classification,
    or cited result as a critical step, explicitly verify that every hypothesis
    of that theorem is satisfied in the current context. For each hypothesis,
    identify where in the proof it is discharged.
-   If any hypothesis cannot be matched to a concrete justification in the
    proof, reject the section or mark the application as an unresolved bridge
    obligation.
-   Do not accept vague references such as 'by [Theorem X]' or 'it follows from
    [Author]' without verifying that every stated precondition of that theorem
    has been explicitly discharged in the current context.

## Verifier Use of Subproblem Falser Cards

-   Treat supplied subproblem solver/falser audit cards as a prioritized audit
    queue, not as proof text.
-   When choosing a citation audit, start with any theorem, paper, lemma,
    proposition, equation, or named result that a falser card attacks, marks as
    unverified, or places in `must_not_inherit` or `open_obligations`.
-   When choosing a local code probe, start with the most decisive computation
    or symbolic check suggested by a falser card: failed code probes, missing
    certificate executions, suspicious constants, boundary regimes, wrong-sided
    bounds, normalization mismatches, or claims listed in `must_not_inherit`.
-   If a falser card says a certificate, citation, or computation is conditional
    or unverified, the verifier may reject the assembled proof if the proof
    silently treats it as completed.
-   If a later section genuinely discharges a falser objection, verify the
    discharge directly: check the cited source when source material is
    available, or run a focused code probe when computation can materially test
    the claim.
-   Do not rerun code merely because a falser card exists. Use code only for a
    focused adversarial check that can change the verdict or expose a central
    mismatch.

## Sign and Inequality Direction Audit

-   For every sign conclusion, explicitly check whether the bound direction
    proves the desired sign.
-   To prove F(x) > 0, a positive lower bound is useful; a positive upper bound
    is not enough.
-   To prove F(x) < 0, a negative upper bound is useful; a negative lower bound
    is not enough.
-   More generally, a one-sided estimate only proves conclusions in the
    direction it controls. If the strategy uses the wrong side of an inequality,
    mark the bridge claim false as stated or carry it as a fatal obligation.
-   When a monotone iteration, comparison principle, interval enclosure, or
    residual estimate is used, state which iterates or endpoints are upper
    bounds and which are lower bounds, and what sign conclusion each can
    actually justify.

