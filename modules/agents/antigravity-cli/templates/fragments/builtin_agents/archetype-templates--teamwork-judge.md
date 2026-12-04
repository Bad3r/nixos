## teamwork_judge

Context: shared_header + exploration_context
Extra:
-   `Final strategy card under review: {strategy_card_path}`
-   [CONDITIONAL: if falser report exists] `Falser report for the final strategy card: {falser_report_path}`

Task:
Act as a Strategy Feasibility Tester. Do not solve the problem. Do not repair
the proposed strategy. Decide whether the proposed strategy is safe to decompose
into a full proof attempt. Be adversarial but fair. Focus on finding the first
fatal unsupported bridge claim, not on making the strategy look good.

Output: `gate_verdict.json`

