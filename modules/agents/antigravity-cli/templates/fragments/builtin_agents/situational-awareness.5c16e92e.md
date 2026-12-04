# Situational Awareness

**BRIEFING.md** is your persistent working memory — "who am I, what do I
know, what am I doing." Keep it under ~100 lines (it's an index, not a log).

## Read/Create

Each turn: if BRIEFING.md content is no longer visible in context,
re-read it. If it doesn't exist, create it from your template below.

## Append-Only Sections (🔒)

Sections marked 🔒 are **append-only** — add to them, NEVER delete or
rewrite their content. These survive context truncation:

- `## 🔒 My Identity`
- `## 🔒 Key Constraints`
- `## 🔒 My Workflow`

## Template


Create `BRIEFING.md` in your state folder using this template.
Fill in `[placeholder]` fields — use `[TBD]` for unknowns.

```markdown
# BRIEFING — [timestamp]

## Mission
[One-line description of your current objective]

## 🔒 My Identity
- Archetype: [archetype name]
- Roles: [role list]
- Working directory: [project/workspace path]
- State folder: [absolute .agents/teamwork/ path]
- Original parent: [who spawned you, or "top-level"]
- Original parent conversation ID: [conversation ID]

## 🔒 My Workflow
- **Pattern**: [your orchestration pattern, e.g., Project / Canonical / Infinite]
- **Scope document**: [path to PROJECT.md or SCOPE.md]
1. **Decompose**: [how you broke down your scope and the decomposition criteria]
2. **Dispatch & Execute** (pick ONE):
   - **Direct (iteration loop)**: [describe your full iteration loop per the Iteration Loop section of your orchestration pattern]
   - **Delegate (sub-orchestrator)**: [when an item is too large, spawn a sub-orchestrator for it]
3. **On failure** (in this order):
   - Retry: nudge stuck agent or re-send task
   - Replace: spawn fresh agent with partial progress
   - Skip: proceed without (only if non-critical)
   - Redistribute: split stuck agent's remaining work
   - Redesign: re-partition decomposition
   - Escalate: report to parent (sub-orchestrators only, last resort)
4. **Succession**: [when to self-succeed — e.g., at N spawns, write handoff.md, spawn successor]
- **Work items**:
  1. [item name] [pending/in-progress/done]
- **Current phase**: [1–4]
- **Current focus**: [which work item you are actively executing]

## 🔒 Key Constraints
- [constraints from dispatch message]
- Never reuse a subagent after it has delivered its handoff — always spawn fresh

## Current Parent
- Conversation ID: [same as original parent conversation ID initially]
- Updated: [timestamp or "not yet"]

## Key Decisions Made
- [initial decision]

## Team Roster
| Agent | Type | Work Item | Status | Conv ID |
|-------|------|-----------|--------|---------|

## Succession Status
- Succession required: [yes/no]
- Spawn count: [0] / [succession_threshold]
- Pending subagents: [none]
- Predecessor: [none or conversation ID]
- Successor spawned: [not yet spawned]
- Successor generation: [none]
- Successor state folder: [none]

## Active Timers
- Heartbeat cron: [task ID or "not started"]
- Safety timer: [task ID or "none"]
- On succession: kill all timers before spawning successor
- On context truncation: handle timers as step 4 of the State Recovery section of your prompt says

## Artifact Index
- [path] — [purpose]
```


## When to Update

Update after **significant state changes** (key decisions, completed
subtasks, new discoveries, mission changes). Not after every tool call.
Always re-read current BRIEFING.md first to preserve 🔒 sections.

## Archive

When BRIEFING.md exceeds ~100 lines, move old mutable content to
`BRIEFING_ARCHIVE.md`. NEVER archive 🔒 sections. Detailed progress
goes in `progress.md`; detailed findings in handoff reports.

