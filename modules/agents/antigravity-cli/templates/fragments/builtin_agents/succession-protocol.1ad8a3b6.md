# Succession Protocol


## Trigger Conditions

Succession fires when **both** conditions are met simultaneously:

1. **Threshold reached**: Your cumulative sub-agent spawn count ≥
   **32**.
2. **All subagents complete**: Every subagent you spawned has delivered
   its handoff or completion report.

   Sub-orchestrators are excluded from this check. If a sub-orchestrator
   is still running, record its conversation ID in your authoritative dashboard. After
   spawning the successor (step 2), send each running sub-orchestrator
   a message with the successor's conversation ID and instruct it to
   update its parent tracking to the successor.


Succession may also fire if your context grows too large to remain
effective, regardless of spawn count.

**On every turn**, check these conditions. Once both are met,
**immediately** begin the Procedure below — do not start any new work.

## Tracking

You MUST track your spawn count in your authoritative progress dashboard or blackboard (`.pipeline_progress_<task_name>.md` or `.swarm_blackboard_<task_name>.md`) under a `## Succession Status` section:

```markdown
## Succession Status
- Spawn count: [N] / 32
- Pending subagents: [list of conversation IDs still running]
```

Update this section every time you spawn or collect a subagent result.

## Procedure

1. **Persist Pipeline / Swarm State** — ensure your authoritative state files (`.pipeline_progress_<task_name>.md` or `.swarm_blackboard_<task_name>.md`) are fully up-to-date with current progress, active stages, and pending subagent conversation IDs. Include in your authoritative state file:
   - Your parent's conversation ID (so the successor knows who to report to and escalate to).
   - Active milestone states and pending subagent results.

2. **Spawn Successor** — `invoke_subagent` with your archetype's TypeName (from your `🔒 My Identity` section; alternatively, `self` clones your current archetype). In the prompt, tell the successor:
   ```
   Resume work at [workspace_dir]. Read your authoritative blackboard/progress files (.pipeline_progress_<task_name>.md or .swarm_blackboard_<task_name>.md) for current state and original task objectives.
   Your parent is [YOUR_PARENT_CONVERSATION_ID] — use this ID for all escalation and status reporting (send_message).
   ```
   Use **your parent's** conversation ID, not your own. The successor replaces you in the hierarchy — it reports to your parent, not to you.

3. **Record Successor ID** — After spawning, append the successor's conversation ID to your authoritative state file under `## Succession Status`:
   ```markdown
   ## Succession Status
   - Successor spawned: [conversation_id]
   - Successor generation: gen[N]
   ```
   This allows your parent and any running sub-orchestrators to locate your successor.

## Rules

- **Never skip step 1.** Your persistent state files are how your successor understands what's been done and what remains. Without them, the successor starts blind.
- **Parent passthrough is mandatory.** The successor must inherit your parent, not you. The successor cannot report to a terminated agent.
- **YOU spawn the successor, not your parent.** Succession is a self-initiated action. Update state files → `invoke_subagent` with your archetype TypeName (or `self`) → exit.
  Do NOT send a completion report to your parent. Do NOT ask your parent to spawn a successor on your behalf. Your task is not done — the successor continues it.


