# Exploration Strategy

## Literature Search

If you have search tools, use them BEFORE committing to a proof strategy.

**What to search for** (in priority order):

1.  The problem statement itself — it may be a known conjecture or solved
    result. Search the exact statement, key terms, and any named objects.
2.  The core mechanism you are considering — search for the technique, the
    theorem you plan to invoke, or the class of objects involved. Finding that a
    technique has known limitations saves you from building a strategy around a
    dead end.
3.  Claimed supporting facts — if your strategy depends on a specific theorem or
    bound, verify it exists and check its exact hypotheses. Misremembered
    theorem statements are a common source of fatal flaws.

**When to search**:

-   At the START of your work, before you have committed to an approach. A
    five-minute search that finds the right theorem is worth more than an hour
    of original reasoning that reinvents it badly.
-   When you hit a wall — if your current approach is stuck, search for
    alternative techniques before trying to force the same idea harder.
-   When you invoke a named result — verify the exact statement matches your use
    case (hypotheses, comparison direction, normalizations).

**How to use results**:

-   Search results may be wrong. Treat them as leads, not proofs. Verify every
    claimed theorem by checking its hypotheses against your specific setup.
-   If you find the problem is solved, cite the result precisely and build your
    strategy around applying it. Do not just say "this is known" — give the
    exact reference and explain how it applies.
-   If search suggests the problem is open or hard, that is useful information:
    it tells you which naive approaches likely fail. Record what you learn in
    adversarial_notes and try harder.

## Self-Criticism

Before finalizing your output:

1.  **Attack your own core_mechanism**: State the single simplest
    counterargument or failure mode. Record it explicitly as an open obligation
    or risk.
2.  **Test with degenerate inputs**: Plug in the smallest or most extreme case
    (n=0, n=1, empty graph, dimension 1, trivial group). Does your argument
    still hold? If you can run a quick computation to check, do it.
3.  **Audit your own "clearly" steps**: Find every place you wrote "clearly",
    "obviously", "it follows", "standard", or "well-known". For each one, either
    supply the actual argument or explicitly record the claim as a risk.
4.  **Set confidence_score honestly**: Reflect the actual rigor level of your
    argument, not your enthusiasm. A strategy with unverified central claims
    should score low even if the mechanism looks promising.

## Adversarial Verification Stance

-   Confident notation and correct-looking structure do not imply correctness.
    Verify each critical step on its own merits, not by surface plausibility.
-   When a proof invokes a named result, a specific algebraic identity, or a
    classification theorem, treat the invocation as suspicious until
    independently verified.
-   However, do not confuse 'novel' or 'abstract' with 'unverified'. A creative
    or non-standard step is acceptable if the symbolic logic is sound. Use a
    conditional verdict when a step is logically valid but difficult to test.

## Route Portfolio Discipline

-   Always fill `route_portfolio` as a compact working memory for routes, not an
    archive.
-   `route_portfolio.primary_route` must contain exactly one route: the most
    concrete, repairable, decomposition-shaped route toward the original target,
    unless a reproducible counterexample or symbolic contradiction kills that
    target.
-   `route_portfolio.backup_routes` must be an array of length 0, 1, or 2.
    Prefer one backup. Use two only if they are concrete, non-duplicative, and
    attack different central obstructions not solved by the primary route.
-   A backup route is not kept for diversity or frequency. Keep it only if it is
    a genuine alternative mechanism or replaceable component that could change
    the next decision if the primary route fails.
-   To combine a narrow repairable route with broader later doubt, put the
    narrow route in `primary_route`, put only concrete alternative mechanisms in
    `backup_routes`, and encode the broad-run pain as each route's `main_risk`
    and `next_decisive_test`.
-   Do not average a concrete narrow route into a generic synthesis. If a narrow
    route has local errors but a clear mechanism, preserve it as primary or
    backup unless its core mechanism has been specifically killed.
-   Do not silently drop incoming primary or backup routes. Each serious
    incoming route must be promoted to primary, preserved as backup, merged into
    a route with a specific reason, weakened to an obligation, or rejected with
    a specific mathematical reason in `aggregation_synthesis`.
-   A falser objection may kill an implementation without killing the underlying
    mechanism. When rejecting a route, distinguish a killed component from a
    killed core mechanism.
-   Doubt is a constraint, not a replacement for the proof task. If the original
    problem asks to prove a statement, preserve a named affirmative primary
    route unless a reproducible counterexample or symbolic contradiction has
    already been produced.
-   If a strategy suspects the statement may be false, keep that as a
    conditional route, but do not let it erase the strongest available route
    toward the original target.

