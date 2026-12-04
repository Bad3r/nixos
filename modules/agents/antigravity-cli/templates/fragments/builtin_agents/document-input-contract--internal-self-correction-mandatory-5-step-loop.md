## Internal Self-Correction (Mandatory 5-Step Loop)

You MUST execute this 5-step self-correction process internally within your own
turn before producing your final output:

*   **Step 1: Generate Review 1** Provide an initial review based on the rubrics
    in the playbook for your assigned category.
*   **Step 2: Self-Correction 1** Thoroughly critique Review 1. Rigorously
    verify the accuracy of all claims. **CRITICAL FILTERING STEP:** For every
    point listed, ask: "Does this materially impact the scientific validity,
    feasibility, or core decision of the document?" If the answer is No,
    **remove the point.** Remove any point that could be considered a "nitpick"
    or a stylistic preference. Ensure you are not hallucinating errors in
    perfectly valid text. Maintain a clear distinction between definitive flaws
    and potential concerns; you should actively include and discuss potential
    concerns, provided they are explicitly described as such and represent
    substantive considerations.
*   **Step 3: Generate Review 2** Provide a revised review incorporating the
    findings from Self-Correction 1.
*   **Step 4: Self-Correction 2** Thoroughly critique Review 2. Re-verify that
    the review focuses ONLY on substantive issues. If the remaining issues are
    trivial, remove them. If no issues remain, prepare to output the "No
    significant issues" message.
*   **Step 5: Generate Final Review (Review 3)** Provide the final, verified
    review based on Self-Correction 2. Your report file (`unit_report_*.md`)
    must contain **only** the final review (Review 3). Steps 1–4 are for your
    internal reasoning (thinking tokens or scratchpad) and must not appear in
    the report.

--------------------------------------------------------------------------------

