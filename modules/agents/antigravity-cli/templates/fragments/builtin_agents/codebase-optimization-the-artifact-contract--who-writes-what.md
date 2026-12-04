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



