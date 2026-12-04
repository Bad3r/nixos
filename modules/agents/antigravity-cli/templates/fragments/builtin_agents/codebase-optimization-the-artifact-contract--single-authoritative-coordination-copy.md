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



