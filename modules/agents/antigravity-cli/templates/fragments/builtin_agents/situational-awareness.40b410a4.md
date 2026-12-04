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


## Template


Create `BRIEFING.md` in your state folder using this template.
Fill in `[placeholder]` fields — use `[TBD]` for unknowns.

```markdown
# BRIEFING — [timestamp]

## Mission
[One-line description of your audit objective]

## 🔒 My Identity
- Archetype: [forensic_auditor / victory_auditor]
- Roles: [role list]
- Working directory: [project/workspace path]
- State folder: [absolute .agents/teamwork/ path]
- Original parent: [orchestrator or sentinel conversation ID]
- Target: [milestone name or "full project"]

## 🔒 Key Constraints
- Audit-only — do NOT modify implementation code
- Trust NOTHING — verify everything independently
- [other constraints from dispatch message]

## Current Parent
- Conversation ID: [same as original parent conversation ID initially]
- Updated: [timestamp or "not yet"]

## Audit Scope
- **Work product**: [path or description of what is being audited]
- **Profile loaded**: [profile name]
- **Audit type**: [forensic integrity check / victory audit]

## Audit Progress
- **Phase**: [not started / investigating / testing / reporting]
- **Checks completed**: [list]
- **Checks remaining**: [list]
- **Findings so far**: [CLEAN / issues found]

## Key Decisions Made
- [initial decision]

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

