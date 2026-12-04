# Shared Header & Reusable Context Blocks

## shared_header

**Prepend to every dispatch prompt:**

```
Working directory: {working_directory}
All scripts and scratch files MUST be written inside this directory.
Identity: {identity}

Problem statement: {problem_text_path}

Current iteration: {iteration}

[CONDITIONAL: if knowledge directory exists]
Knowledge directory: {knowledge_dir}
```

**Include in every prompt (step 4 in the assembly table above):** `Read each file path above with view_file before starting your task.`

## exploration_context

```
Exploration round: {exploration_round}

[CONDITIONAL: if previous proof latex exists from prior iteration]
Previous full-proof draft: {previous_proof_path}

[CONDITIONAL: if previous verification feedback exists from prior iteration]
Previous verification feedback: {previous_feedback_path}
```

## subproblem_context

```
Current subproblem: {subproblem_index} of {total_subproblems}

Assigned subproblem title: {subproblem_title}
Assigned subproblem task: {subproblem_task}
```

## manifest_block

```
[IF manifest-based candidate refs are provided]
Manifest file: {manifest_file_path_1}
Candidate entry indices: {candidate_entry_indices_1}

Manifest file: {manifest_file_path_2}
Candidate entry indices: {candidate_entry_indices_2}

... (repeat for each manifest file)

IMPORTANT: Issue ALL view_file calls CONCURRENTLY in a single turn.
```

## revision_context

```
Full proof draft before revision: {full_proof_path}

Verification review to fix: {verifier_feedback_path}
```

--------------------------------------------------------------------------------

