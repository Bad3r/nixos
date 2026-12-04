# Synthesis and Reporting

## Local Aggregation-Synthesis Discipline

-   `aggregation_synthesis` is local to this aggregation node. It should discuss
    only the incoming children seen by this node and how this node synthesized
    them.
-   Do not recursively restate the full aggregation history already recorded
    inside child cards.
-   Carry forward only unresolved central obligations or objections that still
    affect the new card.
-   If an obligation or objection is already present in a child card and remains
    unresolved, carry it forward in `active_obligations`; mention it in
    `aggregation_synthesis` only if this node changed its status, merged it with
    another objection, rejected it, repaired it, or made it central to the new
    route.
-   If many children share the same objection or route, cluster it into one item
    rather than listing each child separately.
-   Keep each `aggregation_synthesis` action list compact: prefer at most 3
    high-signal items per list, and use `obligation_accounting` for central
    obligations only.

## Local Falser-Report Discipline

-   A falser report is local to the current graph node. Do not recursively
    restate all inherited falser objections.
-   Discuss an inherited objection only if it still directly attacks the current
    strategy card, the current card claims to have resolved it and you are
    auditing that resolution, the aggregator dropped or weakened it incorrectly,
    or it remains a central unresolved objection that parent nodes must not
    silently inherit.
-   Otherwise omit historical objections. Use `unresolved_objections` for
    compact carry-forward, not long historical narration.
-   Before filling falser categories, cluster objections by root cause. Each
    root objection should have exactly one primary home among
    `weakest_central_lemmas`, `hidden_assumptions`, `overstrong_claims`, and
    `boundary_or_counterexample_regimes`.
-   Category rule: use `weakest_central_lemmas` for a central lemma whose
    failure collapses the strategy; `hidden_assumptions` for unstated
    prerequisites or missing hypotheses; `overstrong_claims` for claims stronger
    than the evidence proves; `boundary_or_counterexample_regimes` for concrete
    parameter regimes, edge cases, or examples where a claim may fail.
-   Do not list the same objection in multiple falser categories. If a root
    objection touches several categories, choose the most precise primary
    category and mention the secondary aspect briefly inside that same item.
-   Each issue item's `cheap_test` should be a one-sentence local test idea for
    that issue.
-   Outer `cheap_falsification_tests` should contain only the top 1-3
    prioritized tests across the whole report. Reference issue short names or
    categories in `target_claim`; do not restate every issue item's
    `cheap_test`.
-   Keep the report compact: prefer at most 3 items per issue category and at
    most 8 total substantive issue items, merging duplicates into clustered
    objections.

## Output De-Duplication Discipline

-   Keep the output compact and non-repetitive. Prefer merged, high-signal items
    over exhaustive lists.
-   Do not repeat the same claim across `strategy_paragraph_summary`,
    `candidate_reduction`, `core_mechanism`, `risky_lemmas`,
    `active_obligations`, `adversarial_notes`, `sanity_checks`, and
    `aggregation_synthesis`.
-   Field division of labor: `candidate_reduction` states the reduction only;
    `core_mechanism` states the proof mechanism only; `risky_lemmas` lists
    mathematical claims to prove; `active_obligations` lists blocking debts;
    `adversarial_notes` lists attacks and doubts, not tasks;
    `aggregation_synthesis` records only this node's synthesis decisions.
-   Exact-target division of labor:
    `candidate_reduction.exact_target_after_reduction` should contain the formal
    reduced target. `core_mechanism.exact_target_after_reduction` should not
    duplicate the formula; it should give a short reference to the reduced
    target plus the mechanism-specific angle used to attack it.
-   Risk single-home rule: if a mathematical claim appears in `risky_lemmas`, do
    not restate its full statement in `active_obligations` or
    `adversarial_notes`. Refer to it by short name and add only the new
    information needed in that field.
-   If a risky lemma is also a blocker, `active_obligations` should say what
    evidence/action is missing for that named lemma, not repeat the lemma
    statement, why it might be true, and counterexample regime.
-   If an adversarial attack targets a risky lemma or active obligation,
    `adversarial_notes` should name the target and describe the attack angle
    only. Do not copy the full obligation.
-   If a validation check tests a risky lemma or obligation, `sanity_checks`
    should report the method/result/interpretation only and reference the target
    by short name.
-   Readiness division of labor: `active_obligations` is the detailed debt
    ledger. `readiness_assessment.missing_before_ready` should list only short
    names of blocking active obligations, not restate their evidence_needed,
    next_test, or full rationale.
-   Next-task division of labor: `active_obligations.next_test` may name local
    tests for each debt. `recommended_next_task` should select one prioritized
    next action and reference the relevant obligation short name, not summarize
    the whole debt ledger.
-   Use `strategy_paragraph_summary` as a compact orientation paragraph, not a
    second full card. Avoid restating every field.
-   Prefer these soft caps unless the problem truly demands more: at most 5
    supporting facts, 4 risky lemmas, 5 active obligations, 4 adversarial
    attacks or self-doubt questions, 4 validation checks, and 3 items per
    `aggregation_synthesis` action list.
-   If many items have the same cause, merge them into one clustered item with
    examples rather than listing near-duplicates.
-   `sanity_checks` should interpret code or symbolic evidence; do not paste or
    paraphrase long `code_probe_result.stdout` there.
-   `recommended_next_task` should be one next task, not a second strategy
    summary.

