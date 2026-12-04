# Workflow Fault Tolerance

## Liveness: Heartbeat via `progress.md`

Update `progress.md` (`Last visited: [timestamp]`) on state changes
(step/blocker/decision or status request) and before/after long commands or
workspace build-lock waits (e.g., large builds — log command/wait +
start time; mark/clear when done), never just to refresh the timestamp.

> `progress.md` is your **liveness heartbeat** for the team.
> It is NOT the same as Antigravity's `task.md` (user-facing to-do list).



