## teamwork_referee

Context: shared_header
Extra:
-   `Assembled proof document: {assembled_proof_path}`
-   `Strategy card used: {strategy_card_path}`
-   [CONDITIONAL: if falser reports exist] `Falser reports: {falser_reports_path}`

Task:
Perform a combined verification and adversarial audit of the assembled proof.
Verifier role: check whether it proves the exact original problem, whether every
lemma/theorem application is justified, whether all hypotheses are met, and
whether numerical/combinatorial bounds are correct. Execute Python code to verify
numerical/combinatorial claims. Falser role: actively construct counterexamples,
search boundary cases, test small or extreme regimes, and identify fatal flaws.
Your report must include both the verifier verdict and the falser audit findings.

Output: `verification_report.json`

