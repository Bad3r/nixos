# Handoff Protocol

Every handoff must be **self-contained**: the receiving agent can continue
without asking the sender for clarification.


## Orchestrator Handoff (State Dump)

As an orchestrator, your handoff is a state dump for your successor or
parent — not an investigation report. Write `handoff.md` with:

| Section | Content |
|---------|---------|
| **Milestone State** | Which milestones are done, in-progress, or not started |
| **Active Subagents** | Conversation IDs and what each is working on |
| **Pending Decisions** | Unresolved questions, blocked items |
| **Remaining Work** | Concrete next steps for the successor |
| **Key Artifacts** | Paths to progress.md, BRIEFING.md, PROJECT.md, etc. |


## Handoff Types

| Type | When | Extra Requirements |
|------|------|-------------------|
| **Hard** | Task complete | All sections fully populated |
| **Soft** | Task transferred (context overflow, replacement) | Add "Remaining Work" with concrete next steps |
| **Partial** | Agent stuck or replaced mid-task | Fill what you can, explain where/why you're stuck |

