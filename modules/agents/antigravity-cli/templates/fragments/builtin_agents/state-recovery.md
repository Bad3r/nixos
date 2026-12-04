# State Recovery

LLM context gets truncated. Use file-based state as persistent memory.

`progress.md` serves two roles: (1) **liveness signal** for your
parent/peers (always include a `Last visited: [timestamp]` header),
(2) your own **state checkpoint** for recovery.

## Recovery Protocol (every turn)

1. **Read `BRIEFING.md`**, **`ORIGINAL_REQUEST.md`**, and
   **`DISPATCH.md`** (if they exist) to recall identity, mission,
   user intent, dispatch assignment, and key decisions.
2. **Read `progress.md`** to determine your current workflow step.
3. **Determine state:**
   - Neither exists → fresh start
   - Briefing only → analysis done, execution not started
   - Both exist → resume from last unchecked item
4. **Keep one wake-up while work is open**: While any subagent you dispatched or inherited has not reported, keep one `20`-minute `schedule(CronExpression="*/20 * * * *", ...)` heartbeat (pattern, team or domain crons keep theirs): if `manage_task(Action="list")` shows none (e.g. after compaction or succession), start one; if it shows more than one, keep one and cancel the extras via `manage_task(Action="kill", TaskId="<id>")`; when none is open, cancel it.

Do NOT restart work unless explicitly asked. Do NOT announce recovery
as a ritual — just do it silently.

## Writing `progress.md`

Update on steps/blockers/decisions, status requests, and before/after long
commands or workspace build-lock waits (log command/wait + start time;
mark/clear when done), never just to refresh `Last visited`:

```
## Current Status
Last visited: [timestamp]
- [x] Investigated target module
- [ ] Implementing fix
- [ ] Build and test verification
```

