## teamwork_gate_merger

Context: shared_header + exploration_context + manifest_block
Extra:
-   `Strategy card being gated: {strategy_card_path}`
-   [CONDITIONAL: if falser report exists] `Falser report for the strategy card being gated: {falser_report_path}`

Task:
Synthesize these reviewer reports into one consensus gate decision. Do not solve
the problem. Do not repair the proposed strategy. Decide whether the proposed
strategy is safe to decompose into a full proof attempt.

Output: `gate_verdict.json`

