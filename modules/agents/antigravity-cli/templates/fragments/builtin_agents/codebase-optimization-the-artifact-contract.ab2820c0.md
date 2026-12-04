# Codebase Optimization — The Artifact Contract

The codebase optimization agents coordinate through files under
`<duo_discover_dir>/`. Every one renders this contract so field names and file
ownership cannot drift.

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

## Single authoritative coordination copy

Every role reads and writes `<duo_discover_dir>/` directly, per the ownership
below (prompt-enforced across same-host agents; `cleanroom_eval.py` enforces
clean-room grading isolation in `<evaluator_branch_root>`):

Files                                             | Authoritative location                        | Owners
------------------------------------------------- | --------------------------------------------- | ------
`<w>/io/*` (`signal.json`, `profile.md`, etc.)  | `<duo_discover_dir>/<w>/io/`                  | Worker `<w>` and teamwork_critic
`<w>/view/{brief.md,combiner_spec.md,nudge.md}` | `<duo_discover_dir>/<w>/view/`                | teamwork_optimizer
`<w>/view/seed.json`                              | `<duo_discover_dir>/<w>/view/`                | teamwork_optimizer (`cleanroom_eval.py` normalizes, latches adoption, and rolls back revoked seeds)
`<w>/view/{confirm.json,fidelity.json}`           | `<duo_discover_dir>/<w>/view/`                | teamwork_evaluator, via `cleanroom_eval.py`
`<w>/view/coord.json`                             | `<duo_discover_dir>/<w>/view/`                | `cleanroom_eval.py` (`record` / `sync`)
`bin/cleanroom_eval.py`                           | `<duo_discover_dir>/bin/`                     | Pre-flight bootstrapper
Top-level `<duo_discover_dir>/*`, `trusted/*`     | `<duo_discover_dir>/`                         | Role-partitioned



## Who writes what

Artifact (under `<duo_discover_dir>/` unless noted)                  | Writers                                                                                          | Read by
-------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------ | -------
`TARGET_SPEC.json`, `BASELINE_METRICS.json`                          | teamwork_clarifier (teamwork_optimizer, for a user steer, changes `stopping_criteria` via `TARGET_SPEC.json.tmp` + rename) | everyone
The request record (`.agents/teamwork/ORIGINAL_REQUEST.md`) | **The routing sentinel** (append-only, verbatim) | teamwork_optimizer, teamwork_clarifier
`bin/cleanroom_eval.py`                                              | **Pre-flight bootstrapper** (written and SHA-256 verified during pre-flight)  | everyone who runs it
`baseline/`                                                          | `cleanroom_eval.py sync` (teamwork_optimizer's first `sync` on Turn 1)  | `cleanroom_eval.py`, workers, teamwork_critic
`EVAL_LEDGER.jsonl`, `trusted/snapshots/<cid>/`, `trusted/manifests/<cid>.json`, `trusted/best.json` | **teamwork_evaluator**, via `cleanroom_eval.py`                            | everyone
`trusted/campaign_state.json`, `CAMPAIGN_STATE.json`                 | `cleanroom_eval.py` (`record` and `sync`, under `ledger.lock`; initialized on Turn 1)            | everyone
`BLACKBOARD.md`                                                      | **teamwork_optimizer**                                                  | everyone
`trusted/steer_log.md`                                               | **teamwork_optimizer** (append-only: one line per request entry applied or folded in by setup; kept across resets) | teamwork_optimizer
`<yardstick_dir>/run`                                                | worker `<w>`                                                                                     | worker `<w>`, teamwork_evaluator, teamwork_critic
`<w>/io/signal.json`, `<w>/io/profile.md`                          | worker `<w>`                                                                                     | teamwork_optimizer, teamwork_evaluator, teamwork_critic, teamwork_analyst
`<w>/io/notes.md`                                                    | worker `<w>` (teamwork_critic may **append** `LESSON:` lines only)         | teamwork_optimizer, teamwork_critic, teamwork_analyst
`<w>/io/critique.md`, `<w>/io/flag.md`                             | teamwork_critic (teamwork_optimizer adds `handled_tick` to `flag.md`) | worker `<w>`, teamwork_optimizer, teamwork_analyst
`<w>/view/brief.md`, `<w>/view/combiner_spec.md`, `<w>/view/nudge.md` | **teamwork_optimizer**                                                  | worker `<w>`, teamwork_evaluator, teamwork_critic, teamwork_analyst
`<w>/view/seed.json`                                                 | **teamwork_optimizer** (`cleanroom_eval.py` normalizes, latches adoption, and rolls back revoked seeds) | worker `<w>`, teamwork_evaluator, teamwork_critic, teamwork_analyst
`<w>/view/confirm.json`, `<w>/view/fidelity.json`                    | **teamwork_evaluator**, via `cleanroom_eval.py` (orchestrator initializes slot) | worker `<w>`, teamwork_optimizer, teamwork_critic, teamwork_analyst
`<w>/view/coord.json`                                                | `cleanroom_eval.py` (`record` and `sync`, under `ledger.lock`)                                   | worker `<w>`

Never hand-edit a file owned by another role.



## Where crowns land

-   **`<duo_discover_dir>/baseline/` is never modified** — `cleanroom_eval.py sync`
    snapshots the pristine `mutable_paths` and `immutable_paths` into
    `<duo_discover_dir>/baseline/` on Turn 1 before any crown is published, and
    `cleanroom_eval.py stage` always resets `<evaluator_branch_root>` against
    `<duo_discover_dir>/baseline/` before staging a worker's effective
    `mutable_paths` changes.
-   **Crowns land in `<campaign_root>`**: `cleanroom_eval.py record` and `sync`
    publish each verified crown's effective `mutable_paths` files and deletions
    directly to `<campaign_root>`, and roll back to
    `<duo_discover_dir>/baseline/` when `crown_candidate_id == "pristine"`.
    `trusted/publish.json` records every file a crown wrote or removed, and the
    script only ever touches those files or files backed up in `baseline/`, so
    other user files in `<campaign_root>` (binaries, symlinks, files outside
    `mutable_paths`) are never deleted or overwritten. Both commands also write
    `trusted/campaign_state.json` and `CAMPAIGN_STATE.json` inside
    `<duo_discover_dir>/`.

## Core invariants

1.  **Append-only ledger (`EVAL_LEDGER.jsonl`)**: Every grade appends an entry;
    nothing is ever rewritten or deleted. Post-recording gaming (from a `gaming`
    flag, analyst finding, or orchestrator audit) is recorded via
    `cleanroom_eval.py record --campaign-root="<campaign_root>"
    --duo-discover-dir="<duo_discover_dir>" --worker-id=<owner>
    --revoke-candidate-id=<id> --gaming="<reason>"`, which appends an idempotent
    `{"kind": "gaming_revocation", "revokes_candidate_id": ...}`, recomputes and
    re-publishes the crown, and rolls back any worker confirmed or seeded on
    that candidate. Readers skip entries with `kind` and treat any grade named
    by `revokes_candidate_id` as gaming.
2.  **Fail-closed trusted state, additive updates**: Trusted files
    (`EVAL_LEDGER.jsonl`, `TARGET_SPEC.json`, `BASELINE_METRICS.json`,
    `trusted/*.json`, `view/confirm.json`) fail closed on corruption so ledger
    history and crowns are never silently reset; never blank out a prior
    `confirmed` value on a failed grade. Only an agent's own scratch `io/*.json`
    may be rewritten by its owner if malformed. 

## Field reference

Field names are **exact**; where `cleanroom_eval.py` or a role writes a file,
the schema below is authoritative.

### `<duo_discover_dir>/TARGET_SPEC.json` — teamwork_clarifier

Strict JSON object:

-   `metric_direction`: `"maximize"` or `"minimize"` (required;
    `cleanroom_eval.py` fails closed without a valid direction).
-   `primary_metric`: metric name string.
-   `test_command`: correctness gate command (exit `0` = pass).
-   `benchmark_command`: benchmark command producing the primary metric.
-   `eval_timeout_seconds`: per-command timeout in seconds (default `7200`).
-   `grade_wall_seconds`: wall-clock seconds of one real grade.
-   `mutable_paths`: non-empty list of root-anchored file/directory/glob paths
    workers may edit (`*`/`?` match within path segments; `**` crosses `/`).
-   `immutable_paths`: tests, harnesses, and build configs snapshotted into
    `<duo_discover_dir>/baseline/` and restored before grading.
-   `workspace_subpath`: `<campaign_root>`'s path below its repository root
    (`""` when `<campaign_root>` is the repository root), per *Where the
    files live*.
-   `campaign_start_epoch`: Unix timestamp (`date +%s`) when campaign setup
    started (provenance only).
-   `directive_void_grades`: consecutive non-calibration flat grades on a bound
    worker before teamwork_optimizer auto-voids a
    binding directive (default `6`).
-   `stopping_criteria`: `target_improvement` (relative fraction, e.g. `0.2` =
    20%), `plateau_patience` (consecutive fleet grades), `plateau_threshold`
    (relative fraction, e.g. `0.01`), `max_optimization_minutes`,
    `max_benchmark_attempts`. **`0` on any criterion means open-ended (never
    fires).**
-   `parallel_workers` (max concurrent live workers), `aggregator` (how per-case
    values combine), `weight_field` (per-case weight key or `null`),
    `deterministic` (bool), and `tolerance` (numerical accuracy contract).

### `<duo_discover_dir>/BASELINE_METRICS.json` — teamwork_clarifier

-   `baseline_score`: anchor metric value, the one value `cleanroom_eval.py`
    measures against: the median of `baseline_runs` (the supplied figure when
    they are `[]`).
-   `baseline_runs`: list of sample values (or `[]` when seeded from metadata).
-   `baseline_spread`: noise floor as a **relative fraction** of
    `|baseline_score|` (default `0.01`; `0.0` when `"deterministic": true`;
    never in raw metric units).
-   `known_cases`: exact list of per-case names from the real harness so workers
    name yardstick subparts identically before their first grade.
-   `grade_wall_seconds`: optional measured wall-clock seconds of one grade.

### `<duo_discover_dir>/EVAL_LEDGER.jsonl` — teamwork_evaluator (via `cleanroom_eval.py record`)

Append-only JSON Lines (one JSON object per line). Grade entries have no `kind`
field and carry: `worker_id`, `candidate_id`, `workspace_dir`, `timestamp`,
`epoch`, `applied_mutable_files`, `deleted_mutable_files`,
`ignored_out_of_scope_files`, `test_passed`, `correctness_failed`, `real_score`
(median of `real_runs`), `real_runs`, `runs`, `improvement_vs_baseline`,
`reported_yardstick`, `yardstick_ok`, `yardstick_source`
(`"explicit"` or `"signal"`), `verdict`, `reason`, `confidence`, `certified`,
`steer`, `family`, `target`, `structural`, `purpose` (`"optimize"` or
`"calibration"` — calibration grades count toward `max_benchmark_attempts`,
reset `flat_streak` when they establish a new crown, and otherwise do not count
toward stall retirement or plateau patience), `calibration_downgraded` (`true`
when a staged calibration run hit the cap concurrently and was preserved as
`"optimize"`), `seed_same` / `duplicate` / `refused_reason` (passing grades
identical to baseline/seed or an earlier passing grade of the same worker are
recorded but refused for confirm and crown), `content_hash`, `yardstick_hash`,
`gaming`, `gaming_reason`, and `notes`.

**Revocation entries** (`cleanroom_eval.py record
--campaign-root="<campaign_root>" --duo-discover-dir="<duo_discover_dir>"
--worker-id=<owner> --revoke-candidate-id=<id> --gaming="<reason>"`) append
`{"kind": "gaming_revocation", "revokes_candidate_id": "<id>", "worker_id":
"<w>", "reason": "<reason>", "timestamp": "<UTC>", "epoch": 0.0}`. Readers skip
entries with `kind` and treat any grade named by `revokes_candidate_id` as
gaming (also summarized in `revoked_candidates` in `campaign_state.json`).

### `trusted/best.json`, `trusted/manifests/<cid>.json`, `trusted/campaign_state.json` & `trusted/steer_log.md`

-   `trusted/best.json`: `crown_score`, `crown_worker` (`"baseline"` or `<w>`),
    `crown_candidate_id` (`"pristine"` or `<cid>`), `content_hash`,
    `snapshot_path`, optional `technique_family` and `target_region` (when
    non-pristine), `test_passed` (`true`), and `updated_at`.
-   `trusted/manifests/<cid>.json`: `candidate_id`, `worker_id`, `files` (sorted
    effective `mutable_paths` relative paths in `trusted/snapshots/<cid>/`),
    `deleted_files` (sorted baseline effective `mutable_paths` relative paths
    removed by `<cid>`), `content_hash`, `real_score`, and `timestamp`.
-   `trusted/campaign_state.json` (also written to
    `<duo_discover_dir>/CAMPAIGN_STATE.json`): `campaign_root`,
    `duo_discover_dir`, `spec_fingerprint`, `problem_mode`
    (`"single_file"` when `<duo_discover_dir>/baseline/` has 1 effective
    `mutable_paths` file, else `"multi_region"`), `metric_direction`,
    `baseline_score`, `noise_threshold`, `crown_candidate_id`, `crown_worker`,
    `crown_score`, `crown_improvement_vs_baseline`, `total_evaluations`,
    `revoked_candidates`, `plateau_flat_streak`, `worker_non_cal_evals`,
    `worker_flat_streaks` (`{"<w>": <consecutive_non_cal_flat_grades>}`),
    `retired_workers`, `worker_workspaces` (`{"<w>": "<worker_branch_root>"}`),
    `next_worker_id` (next unused `"wNN"` ID across active, retired, and
    resumed workers), `tick`, `optimization_seconds_used` and
    `optimization_minutes_used` (time spent optimizing, summed across resumes;
    reset only with the campaign), `optimization_minutes_remaining` (when
    `max_optimization_minutes > 0`), `last_active_epoch`, `finished`, and
    `updated_at`.
-   `trusted/steer_log.md` (teamwork_optimizer,
    append-only, kept across resets): one line
    `User steer <entry heading>: <action>` per request-record entry applied
    or folded in by setup.



### `<w>/io/signal.json` & `<w>/io/profile.md` — worker `<w>`

```json
{
  "workspace_dir": "<worker_branch_root>",
  "stage": "scout | climb",
  "target": "<sub-problem>",
  "family": "<structural axis — deduplication keys on family, not target>",
  "yardstick_best": 0.0,
  "yardstick_ok": true,
  "structural": false,
  "coverage": 0.0,
  "candidates": [{"target": "...", "yardstick": "...", "est_headroom": 0.0, "est_cost": 0.0, "est_fidelity": 0.0}],
  "validation_table": [{"candidate": "...", "yardstick": 0.0, "full": 0.0}],
  "ask": null,
  "accepted_seed_candidate_id": "",
  "acknowledged_revoked_seed": "",
  "coverage_response": null,
  "combine_plan": null,
  "done": false
}
```

Set `yardstick_best` and `yardstick_ok` (`false` if the yardstick crashed or
failed its check) in `<duo_discover_dir>/<w>/io/signal.json` for the **exact
candidate being confirmed** before requesting a clean-room grade. Use
`coverage_response`
(`{"accepted": <true|false>, "reason": "<one line>", optional "seed_candidate_id": "<seeded_from>"}`)
to accept or decline a brief's coverage proposal or a staged seed (alongside
`"accepted_seed_candidate_id": "<seeded_from>"` when adopting a seed; non-seed
refusals omit `seed_candidate_id` and keep `accepted_seed_candidate_id`
intact).
`io/profile.md` is one table row per region so the coverage map can rank
regions by remaining cost (`cost_share / best_speedup`):

```markdown
| region | cost_share | best_speedup |
| ------ | ---------- | ------------ |
| <region> | <fraction of total cost> | <1.0 until a confirm lands there> |
```

### `<w>/io/flag.md` — teamwork_critic

A short escalation the critic writes and teamwork_optimizer acts on:

```markdown
# Flag: <gaming | lying-yardstick | collision>

-   worker: <worker_id>
-   timestamp: <UTC>
-   handled_tick: <tick, added by the orchestrator after acting on it>

<detail: what you found and the evidence>
```

The heading's word is the flag's `reason_code`.



### `<w>/view/seed.json`, `<w>/view/combiner_spec.md`, `<w>/view/nudge.md` — teamwork_optimizer

-   `seed.json`: `seeded_from` (`"pristine"` or resolved `<candidate_id>`),
    `seed_dir` (`<duo_discover_dir>/baseline` or
    `<duo_discover_dir>/trusted/snapshots/<candidate_id>`), `manifest_path`
    (`null` or `<duo_discover_dir>/trusted/manifests/<candidate_id>.json`),
    `floor`, `content_hash`, `seed_regions`, `single_surface` (`problem_mode ==
    "single_file"` or `seed_regions` covers all effective `mutable_paths`
    files), `note`, optional `peers`
    (`[{"worker_id", "candidate_id", "seed_dir", "snapshot_dir", "manifest_path", "floor", "real_score", "content_hash"}]`
    for combiners), and (when re-seeding a running worker) `staged: true`,
    `prior_seeded_from`, `prior_floor`, and `prior_content_hash` (active only
    once the worker opts in for that exact `<candidate_id>` via
    `accepted_seed_candidate_id == seeded_from` or
    `coverage_response.seed_candidate_id == seeded_from` with `accepted: true`,
    or `acknowledged_revoked_seed == revoked_seed` after a revocation rollback,
    at which point `cleanroom_eval.py` latches `staged: false, adopted: true,
    adopted_at_cid, adopted_at_worker_evals, adopted_at`; if `<seeded_from>` or
    any entry in `peers`, or the prior seed the worker adopted, is later
    revoked, `cleanroom_eval.py` prunes revoked `peers`, sets `staged: true,
    adopted: false, revoked_seed: "<revoked_ids>"` (a comma-separated list
    that keeps every unacknowledged revocation; copy it whole),
    and rolls `seed.json` back to `(prior_seeded_from, prior_floor)` or
    `"pristine"` without directly mutating live `<worker_branch_root>` across
    branches — `cleanroom_eval.py stage` refuses staging until the worker
    restores its branch from `seed_dir` and acknowledges `revoked_seed` in
    `io/signal.json`, at which point post-adoption flat counting resets).
    Re-seeding is refused while `grade_in_flight` is `true`. Combiners also get
    `view/combiner_spec.md` naming baseline/seed/peer files and hunk ranges.
-   `nudge.md`: the orchestrator's current structured directive, overwritten
    in place. The heading is the `action` (`guidance`, `binding_redirect`,
    `rescope_in_place`, `diversify_technique_family`, or `user_steer`);
    fields that do not apply are omitted:

    ```markdown
    # Nudge: <action>

    -   binding: <true or false>
    -   directive_type: <assign-explorer | force-combine | profile-region>
    -   source: <user_steer, analyst, ...>
    -   target_region: <region>
    -   technique_family: <family>
    -   colliding_with: <worker_id>
    -   yardstick_hash: <flagged yardstick hash, for rescope_in_place>
    -   issued_at_worker_grades: <worker's non-calibration grade count when issued>
    -   void_after_grades: <grades after which a binding nudge expires>
    -   voided_tick: <tick, once voided>
    -   timestamp: <UTC>

    <directive, then the reason>
    ```



### `<w>/view/confirm.json`, `<w>/view/fidelity.json`, `<w>/view/coord.json` — `cleanroom_eval.py` / teamwork_optimizer

-   `confirm.json`: `confirmed` (worker's best real score),
    `confirmed_candidate_id`, `threshold` (relative fraction of
    `|baseline_score|`), `known_cases`, `last_eval`,
    `fidelity_verdict`, `grades_in_flight` (map of active grade IDs to `since`,
    `eval_dir`), and `grade_in_flight` (`true` while any grade is staged — never
    retire or re-seed a worker with `grade_in_flight: true`).
-   `fidelity.json`: `good_streak`, `verdict` (`"GOOD"`, `"BAD"`,
    `"NOT-DETERMINED"`), `reason`, `confidence` (`"full"` = whole ranking
    vouched for; `"top-1-only"` = only #1 pick vouched for or inverted;
    `"directional-only"` = rank order holds, magnitude off; `"provisional"` =
    lean only; `"abstain"` = insufficient evidence), `confidence_score`,
    `certified` (`true` once `good_streak >= 2` across consecutive `GOOD` grades
    that each added a new distinct state, with no non-`GOOD` verdict in
    between), `steer`, `rebuild_trigger` (`true` = rebuild yardstick outright),
    `kendall_tau`, `pair_count`, `reason_code`.
-   `coord.json`: `crown` (`worker_id`, `candidate_id`, `real_score`),
    `collisions` (active non-retired peers whose latest **confirmed** win shares
    both `family` and `target`: `[{"worker_id", "target", "family", "confirmed"}]`),
    `suggestion` (optional short non-binding proposal string set by teamwork_optimizer via `cleanroom_eval.py sync
    --suggestions-json`, else `""`), `problem_mode`, `single_surface`, `tick`,
    `timestamp`. 

