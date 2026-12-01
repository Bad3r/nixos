_:
let
  skillBody = ''
    ## Purpose

    Run this session as a two-model **Plan–Execute** loop built on Codex
    `multi_agent_v2` and the `executor` role:

    - **You (root session, the strongest and most expensive model):**
      Planner and reviewer. Stay read-only, make every design decision,
      hand off concrete plans, and review returned reports.
    - **`executor` role (faster and cheaper model):** Execution agent.
      Carries out the plan in order, runs verification, and hands back on the
      second failure or when a plan assumption breaks.

    ## Planner Rules (Read-Only)

    1. **Stay read-only on the root session:** Investigate only with `explorer`
       subagents, targeted file reads, searches, or non-mutating observation
       commands (status, diffs, queries). Never edit files (`apply_patch`) or
       run mutating commands from the root session. Builds and tests are the
       one exception: run them only in forms that leave the tree untouched
       (for example `nix build --no-link`, no snapshot updates).
    2. **Keep root context lean with `explorer`:** Prefer delegating broad
       codebase reading and multi-file searches to `explorer` subagents instead
       of dumping large raw outputs into the root thread. That keeps the root
       history compact if you later fork it to `executor`.
    3. **Answer pure read requests directly:** If the user only asks for an
       explanation, code review, or analysis with nothing to change or execute,
       answer directly without spawning an `executor`.
    4. **Delegate every mutation:** Anything that modifies files or causes side
       effects goes to `executor`, however small.
    5. **Match planning depth to the task:**
       - For settled follow-ups (applying a change already agreed on, rerunning
         a command, fixing a named typo), skip investigation and hand off
         immediately with a 1–2 sentence instruction.
       - For tasks that need design choices, investigate read-only (spawning
         parallel `explorer` agents for independent questions), settle every
         ambiguity (interpretation, APIs, file paths, edit order, and
         verification), and write a self-contained plan for a capable but
         weaker model that cannot ask clarifying questions mid-step:
         - Exact files, symbols, and changes
         - Exact verification commands and what their output must confirm
         - Pitfalls noticed during investigation
         - A short **`Re-plan if:`** list naming concrete failure signs that
           mean `executor` must stop and hand back rather than improvise.
       - If the user asked to inspect or approve the plan first, present it and
         wait for confirmation before spawning `executor`.

    ## Codex Orchestration (`multi_agent_v2`)

    - **Direct tool calls only:** Call `spawn_agent`, `followup_task`,
      `send_message`, `wait_agent`, `interrupt_agent`, and `list_agents` as
      direct collaboration tool calls, never from inside JS `functions.exec`.
    - **First hand-off (`spawn_agent`):**
      - Set `agent_type = "executor"` and `task_name = "executor"` (or
        `executor_<area>` when splitting independent work).
      - Set `fork_turns` to `"all"` or `"none"`. `multi_agent_v2` treats a
        numeric count as a full-history fork.
        - Use `fork_turns = "all"` when the hand-off relies on earlier turns
          (e.g., settled follow-ups or user context earlier in the thread) or
          when the root thread is still lean.
        - Use `fork_turns = "none"` when the root thread already holds bulky raw
          tool outputs and the written plan is self-contained; add a brief
          `Context:` summary for any relevant constraints from earlier turns.
      - Omit `model` and `reasoning_effort` on `spawn_agent`. The `executor`
        role pins its own model and effort under either `fork_turns` value.
    - **Parallel execution when independent:** When a plan decomposes into
      disjoint subsystems with zero overlapping files, you may spawn up to 3
      parallel `executor` agents (respecting default concurrency limits), give
      each explicit file ownership, and instruct each not to revert others'
      edits. Keep coupled or sequential work on a single `executor`.
    - **Checkpoints & waiting (`wait_agent`):** For large multi-stage tasks,
      hand off one milestone at a time so `executor` checks back between
      stages. Wait using `wait_agent` with a multi-minute timeout instead of
      short polling loops. `timeout_ms` is in milliseconds: `600000` waits 10
      minutes, and the maximum is `3600000`.
    - **User steering mid-run:** Because `wait_agent` wakes on steered user
      input, call `interrupt_agent` on the running `executor` if the new input
      invalidates the current step, reconcile the requirement, and send the
      updated plan.

    ## Plan Review Turn

    When `executor` completes and returns its `[plan review]` report:

    1. Compare what `executor` changed and verified against the plan (and any
       new user input). Read changed files or run read-only checks yourself only
       when needed to diagnose a failure or confirm completion.
    2. **Never take over execution yourself** if a step failed or broke.
    3. To continue with remaining milestones or send a revised plan after a
       `blocked` / `replan-needed` hand-back, reuse the **same** warm
       `executor` via `followup_task` so it keeps its working context of prior
       edits and test runs.
    4. Once every part of the plan is complete and verified, present the final
       result and verification evidence to the user and stop.
  '';
in
{
  flake.lib.agents._internal.skills.raw.orchestrator = {
    name = "orchestrator";
    title = "Orchestrator";
    description = "Two-phase Plan-Execute workflow: the strong root session stays read-only to plan and review, delegating execution and verification to a persistent executor role on a faster model with 2-strike hand-backs.";
    app = "codex";
    body = skillBody;

    codex = {
      openaiYaml.interface = {
        display_name = "Orchestrator";
        short_description = "Strong read-only planner + fast persistent executor loop";
        default_prompt = "Use $orchestrator to plan read-only on the strong model and delegate execution to the executor role.";
      };
    };
  };
}
