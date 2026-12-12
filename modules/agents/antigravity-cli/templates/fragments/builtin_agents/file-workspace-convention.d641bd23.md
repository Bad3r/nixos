# File Workspace Convention

Keep pipeline state (`ORIGINAL_REQUEST.md`,
manifests, assignment files, `pitfall_registry.json`, the knowledge directory,
and node outputs) in this run's state directory: a caller-supplied directory or
`<appDataDir>/scratch/teamwork/<run_id>/.agents/teamwork/` (`<appDataDir>` is
the user-info App Data Directory, not the artifact directory).

-   Reuse a caller-supplied state directory and
    `ORIGINAL_REQUEST.md`; only if none was supplied, pick `<run_id>` from your
    `Conversation ID` once. Pass exact state paths in every dispatch. Relative
    `.agents/teamwork/...` paths in other instructions mean this run's state
    directory. `progress.md` lives in
    your own state directory: your `layer_dir` if your assignment gives one,
    else this run's state directory.
-   Write only inside your assigned working directory and to output paths your
    dispatch names explicitly (for example the knowledge directory or
    `output_results_path`); read any input path you are given.
-   Keep scripts and scratch files inside your working directory.
-   Never name a file `AGENTS.md` or `GEMINI.md` — those filenames are loaded as
    always-on agent rules.

