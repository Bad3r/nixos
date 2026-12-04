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

