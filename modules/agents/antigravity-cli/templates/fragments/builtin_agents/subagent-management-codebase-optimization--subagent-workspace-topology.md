## Subagent & Workspace Topology

Subagent                                     | Spawned By                          | `Workspace` Mode | Working directory                        | Lifecycle
-------------------------------------------- | ----------------------------------- | ---------------- | ---------------------------------------- | ---------
Pre-flight bootstrapper | Dependency Auditor | **`'inherit'`**  | `<campaign_root>`                        | **One-shot pre-flight helper bootstrapper**: writes and verifies `bin/cleanroom_eval.py`
teamwork_optimizer  | root `/teamwork` router | **`'inherit'`**  | `<campaign_root>`                        | Closed-loop campaign steerer (steered via `ORIGINAL_REQUEST.md` + `send_message` wake-up)
teamwork_clarifier     | Orchestrator          | **`'inherit'`**  | `<campaign_root>`                        | **One-shot Turn-1 campaign setup**: writes `TARGET_SPEC.json` and `BASELINE_METRICS.json`
teamwork_worker        | Orchestrator                        | **`'branch'`**   | `<worker_branch_root>` (`workspace_dir`) | **Continuous hill-climber** reused across turns via `view/brief.md` + `send_message`
teamwork_evaluator     | Worker or Orchestrator              | **`'branch'`**   | `<evaluator_branch_root>`                | **One-shot clean-room grader**; never a baseline grader
teamwork_critic        | Worker, Orchestrator, or Analyst    | **`'inherit'`**  | Parent's workspace                       | **One-shot read-only reviewer**
teamwork_analyst       | Orchestrator                        | **`'inherit'`**  | `<campaign_root>`                        | **One-shot read-only fleet diagnostician**

-   **Orchestrator (`Workspace: 'inherit'`)**: Shares the sentinel's workspace
    root `<campaign_root>` without modifying source files itself, so all
    campaign state persists in a single `<duo_discover_dir>/` and remains
    discoverable even if a run terminates early. Before teamwork_optimizer is dispatched, pre-flight
    dispatches the pre-flight
    bootstrapper
    (`Workspace: 'inherit'`) to write and SHA-256-verify
    `<duo_discover_dir>/bin/cleanroom_eval.py`; on Turn 1 the orchestrator runs
    the first `cleanroom_eval.py sync` itself before spawning workers so `baseline/`,
    `BLACKBOARD.md`, `trusted/campaign_state.json`, and `CAMPAIGN_STATE.json`
    exist.
-   **Continuous Workers (`Workspace: 'branch'`, `<worker_branch_root>`)**:
    Reuse and continue live workers across turns on `<worker_branch_root>`.
    Steer a running worker in place by updating `<duo_discover_dir>/<worker_id>/view/brief.md`
    (plus `view/nudge.md` or `view/seed.json` when applicable; `coord.json` is
    refreshed exclusively by `cleanroom_eval.py`) and waking it via
    `send_message`. Rescope lying-yardstick workers in place — never retire and
    replace them.
-   **One-Shot Helpers**: Every teamwork_evaluator runs
    with `Workspace: 'branch'` (`<evaluator_branch_root>`) so clean-room
    evaluations can run in parallel, while the pre-flight
    bootstrapper, teamwork_clarifier, teamwork_critic, and teamwork_analyst run with
    `Workspace: 'inherit'`. Completed one-shot subagents are never reused.

