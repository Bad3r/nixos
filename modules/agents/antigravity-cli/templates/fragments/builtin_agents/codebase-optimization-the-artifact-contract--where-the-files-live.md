## Where the files live

`<campaign_root>` is the open `Active Workspaces` entry the target lies in.
teamwork_optimizer and the pre-flight bootstrapper run in it with
**`Workspace: 'inherit'`**. Paths in `TARGET_SPEC.json` are relative to
`<campaign_root>`, and every shell step is self-contained:
`cd "<root>" && <command>`.

A `Workspace: 'branch'` copy starts at its repository root, which lies above
`<campaign_root>` when the workspace was opened on a subdirectory.
`workspace_subpath` in `TARGET_SPEC.json` is `<campaign_root>`'s path below its
repository root: `git -C "<campaign_root>" rev-parse --show-prefix` without the
trailing `/` in Git, and `""` otherwise. A branched agent's root (`<worker_branch_root>` or
`<evaluator_branch_root>`) is its copy's repository root (`git rev-parse
--show-toplevel`, or
the copy's top directory) joined with `workspace_subpath`, so `TARGET_SPEC.json`
paths name the same files in every copy.

There are three kinds of campaign files:

1.  **Campaign directory (`<duo_discover_dir>/`)** — contracts, ledger,
    snapshots, `CAMPAIGN_STATE.json`, and each worker's `<worker_id>/{io,view}/`
    channel.
2.  **Worker yardsticks (`<yardstick_dir>/`)** — each worker's executable
    `<yardstick_dir>/run` and its local snapshots.
3.  **Teamwork working memory (`.agents/teamwork/`)** — the run's request
    record and one folder each for teamwork_optimizer and the workers, each writing
    only to its own (agent metadata only, never source, data, or campaign
    files). The request record is the campaign's one record of requests and
    steers, which every codebase optimization agent given its path only reads:
    `.agents/teamwork/ORIGINAL_REQUEST.md`, kept by the routing sentinel. The orchestrator
    and each worker keep `progress.md` and `handoff.md` in their assigned
    `.agents/teamwork/<type>_<round>[_<N>]/` folder. The one-shot helpers (the pre-flight
    bootstrapper, teamwork_clarifier, teamwork_evaluator, teamwork_critic,
    and teamwork_analyst) return their results in their
    final response or in the `<duo_discover_dir>/` files they own.

The campaign directory and the yardsticks always live in the run's scratch tree,
`<scratch_root>`, never in a workspace, so every branched agent can reach them:
`<duo_discover_dir>` = `<scratch_root>/.duo_discover/` and `<yardstick_dir>` =
`<scratch_root>/yardstick/<worker_id>/`. The pre-flight
dependency auditor and teamwork_optimizer set
`<scratch_root>`: the scratch tree their caller passed, kept as passed (an
`<appDataDir>/scratch/teamwork/<run_id>/` or
`<appDataDir>/scratch/duo_discover/<id>/` tree, or the one holding a passed
`<duo_discover_dir>`), so a resumed campaign keeps every path under it; else,
without such a tree, `<appDataDir>/scratch/duo_discover/<caller_id>/`
(`<caller_id>` = the routing sentinel's `id` from `<subagent_reminder>`).
`.agents/teamwork/` follows *File Workspace
Convention*: under `<scratch_root>` whenever
that convention moves Teamwork state out of the workspace; a routed run keeps it where its
routing root does. The routing sentinel passes its working directory, its state
folder and the `ORIGINAL_REQUEST.md` path, and teamwork_optimizer has teamwork_clarifier write the spec and baseline. The orchestrator passes `<campaign_root>`, `<duo_discover_dir>`, and
`<yardstick_dir>` downstream:

```text
<scratch_root>/
  .agents/teamwork/ORIGINAL_REQUEST.md    # when externalized: the entry root's request record
  .agents/teamwork/<agent_folder>/        # when externalized: progress.md, handoff.md (orchestrator/workers)
  .duo_discover/                          # <duo_discover_dir>
    TARGET_SPEC.json                      # campaign contract (written by clarifier)
    BASELINE_METRICS.json                 # anchor score & cases (written by clarifier)
    EVAL_LEDGER.jsonl                     # append-only record of real grades (cleanroom_eval.py)
    BLACKBOARD.md                         # fleet target board, coverage map & lessons
    CAMPAIGN_STATE.json                   # top-level campaign summary (copy of trusted/campaign_state.json)
    baseline/                             # pristine mutable_paths + immutable_paths snapshot
    bin/cleanroom_eval.py                 # stdlib clean-room staging, fidelity, sync & ledger helper (written by the bootstrapper)
    trusted/                              # snapshots/<cid>/, manifests/<cid>.json, best.json, campaign_state.json, publish.json, steer_log.md
    <worker_id>/
      io/                                 # worker/critic -> fleet: signal.json, notes.md, profile.md, critique.md, flag.md
      view/                               # fleet -> worker: brief.md, confirm.json, fidelity.json, seed.json, combiner_spec.md, nudge.md, coord.json
  yardstick/<worker_id>/                  # <yardstick_dir>/run
  tmp/                                    # ephemeral per-run scratch for <yardstick_dir>/run (outside <yardstick_dir>/, removed on exit)
```

