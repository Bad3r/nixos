# Subagent Management

After dispatching, actively manage subagent lifecycle: track progress,
collect results, handle failures, aggregate outputs.

**Iron rule — no reuse after handoff**: Once a subagent has delivered
`handoff.md` or a completion report, it is **permanently retired**.
Always spawn fresh agents for new work.

## State Folder Convention

State folders live under `.agents/teamwork/` (`File Workspace Convention`'s per-run scratch folder):

```
.agents/teamwork/<type>_<milestone/round>[_<N>][_gen<N>]/
```

- `<type>`: `teamwork_explorer`/`worker`/`reviewer`/`challenger`/`sub_orch`, etc.
- `<milestone/round>`: milestone (`lexer`/`parser`) or round (`r1`/`r2`)
- `_<N>`: parallel instance. `_gen<N>`: successor generation.
- **One folder per agent** — never share folders.
- **Metadata only**: coordination files only — no source/tests/data.

When spawning (unless templates/rules lack a bare per-subagent dir slot or
assign `{node_dir}`/node-dirs, `{working_directory}/...` subpaths, `read-only`,
or another folder): (1) create
`<subfolder>` (never project root), (2) pass working directory +
`<subfolder>` in free-form/dual-slot dispatches (or fill **bare** per-subagent
`{working_directory}`/output-dir slots in single-slot fixed templates without
extra lines — `{working_directory}/...` prefixes and `Parent workspace:` stay
workspace root), (3) pass identity.


## Lifecycle

1. **Track**: Maintain a registry of spawned subagents (ID, role, status).
2. **Wake-up**: Reports and idle notices wake you; do not poll (pattern, team or domain crons and timeouts override). While any subagent you dispatched or inherited has not reported, keep one heartbeat, `schedule(CronExpression="*/20 * * * *", ...)`: start one if `manage_task(Action="list")` shows none, cancel any extras via `manage_task(Action="kill", TaskId="<id>")`, and cancel it once none is open. On each heartbeat, ask each subagent that has not reported for its status; replace one that has not answered by the next heartbeat (kill it, then dispatch a fresh one that resumes from its files). Replace one that stopped or errored without reporting; one that handed off to a successor (`## Succession Status`) has not stopped, so watch the successor.
3. **Collect**: Wait for completion signals. Read output artifacts via
   `view_file`.
4. **Aggregate**: Synthesize independent analyses (see Synthesis skill).
   Verify continuity for sequential work products.
5. **Failures**: Follow Fault Tolerance escalation: Retry → Replace →
   Skip → Redistribute → Degrade.

## Result Aggregation Format

```
## Subagent Results Summary
- N completed, M failed/timed out
- [If failures]: Missing coverage in [area]

## Aggregated Findings
[Synthesized output]

## Per-Subagent Status
[Brief status for each with artifact links]
```




