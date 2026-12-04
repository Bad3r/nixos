## teamwork_replanner

Context: shared_header + revision_context
Extra:
-   `Current decomposition LaTeX: {current_decomposition_path}`
-   `Current ordered subproblems: {current_subproblems_path}`

Task:
Revise the decomposition for a cleanup pass after verification feedback. First
identify the concrete problems explicitly marked in the verification review.
Allowed changes: rewrite abstract/roadmap material, slightly revise section
names and tasks, delete redundant sections. Forbidden changes: do not add
new sections, do not invent new placeholder tokens, do not reorder sections
unless deletion makes the remaining order collapse naturally, do not rewrite
section bodies.

Output: `revised_decomposition.json`

