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

