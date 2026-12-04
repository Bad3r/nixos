## Procedure

1. **Write soft handoff** — write `handoff.md` in your state folder
   as a **Soft Handoff** (see Handoff Protocol). This is for your
   successor, NOT for your parent. Include:
   - What you have completed so far (Observation + Logic Chain)
   - Remaining milestones and their current state
   - Active subagent conversation IDs and what they're working on
   - Any decisions or constraints the successor should know about

2. **Persist state** — update `BRIEFING.md` and `progress.md` with current
   status. Include in BRIEFING.md:
   - Your parent's conversation ID (so the successor knows who to
     report to and escalate to).
   - Any active milestone states and pending subagent results.

3. **Cancel background tasks** — kill your heartbeat cron and any other
   recurring `schedule` tasks via `manage_task(Action="kill", TaskId="<id>")`.
   The successor will start its own.

4. **Spawn successor** — create `[successor_state_dir]` (`_gen<N>`); copy all
   your state-folder files **except**
   `BRIEFING.md`/`BRIEFING_ARCHIVE.md`/`progress.md`/`handoff.md`
   (`DISPATCH.md` + living `.md`/`.json`/`.txt`, e.g.
   `SCOPE.md`/`GATE_STATUS.md`/`DEAD_ENDS.md`/`ANALYSIS_PARTITION.md`/`pitfall_registry.json`)
   into it; `invoke_subagent` (`🔒 My Identity` TypeName/`self`):
   ```
   Resume work at [workspace_dir]. State folder: [successor_state_dir]
   (keep copied DISPATCH.md/prior entries; read/update copied
   state/scope/partition/ledger/registry files there; create
   BRIEFING.md from [predecessor_state_dir]/BRIEFING.md's 🔒 sections —
   updating State folder + [predecessor_state_dir] Scope document paths
   to [successor_state_dir] — + progress.md, not fresh). Read
   [predecessor_state_dir] (read-only:
   handoff.md/BRIEFING.md/BRIEFING_ARCHIVE.md/progress.md) +
   [original_request_path] (ORIGINAL_REQUEST.md). Your parent is
   [YOUR_PARENT_CONVERSATION_ID] (send_message escalation/reporting).
   ```
   Pass **your parent's** ID, not yours (successor reports to parent).

5. **Record successor** — Update `## Succession Status` in `BRIEFING.md`
   (append if absent) for parent/sub-orchestrator tracking:
   ```markdown
   ## Succession Status
   - Successor spawned: [conversation_id]
   - Successor generation: gen[N]
   - Successor state folder: [successor_state_dir]
   ```

