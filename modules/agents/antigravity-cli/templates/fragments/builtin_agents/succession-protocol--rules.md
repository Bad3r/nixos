## Rules

- **Never skip step 1.** The handoff is how your successor understands
  what's been done and what remains. Without it, the successor starts blind.
- **Never skip step 3.** Orphaned crons on a dead agent waste resources
  and generate noise.
- **Parent passthrough is mandatory.** The successor must inherit your
  parent, not you. The successor cannot report to a terminated agent.
- **YOU spawn the successor, not your parent**: write state files → cancel
  crons → create `_gen<N>` folder → `invoke_subagent` (your archetype TypeName
  or `self`) → exit. Do NOT send a completion report or ask your parent to
  spawn the successor; the successor continues your task.


Your roles require these additional BRIEFING sections:

