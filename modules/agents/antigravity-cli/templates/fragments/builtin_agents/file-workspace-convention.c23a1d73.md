# File Workspace Convention

Keep pipeline state (`ORIGINAL_REQUEST.md`,
manifests, assignment files, `pitfall_registry.json`, the knowledge directory,
and node outputs) in this run's state directory: a caller-supplied directory or
`<appDataDir>/scratch/teamwork/<run_id>/.agents/teamwork/` (`<appDataDir>` is
the user-info App Data Directory, not the artifact directory).

-   Use the exact state directory and
    `ORIGINAL_REQUEST.md` paths passed by the orchestrator (never invent a new
    `<run_id>`). 
-   Write only inside your assigned working directory and to output paths your
    dispatch names explicitly (for example the knowledge directory or
    `output_results_path`); read any input path you are given.
-   Keep scripts and scratch files inside your working directory.
-   Never name a file `AGENTS.md` or `GEMINI.md` — those filenames are loaded as
    always-on agent rules.

**Disk hygiene:** Unless your prompt explicitly names a path, never put clones,
builds, virtualenvs, datasets, or temporary files (including `TMPDIR` and
`pytest --basetemp`) under `/tmp` or the system temp directory. When you need
scratch space, use `<appDataDir>/scratch/teamwork_tmp/<conversation-id>`
instead (or `<appDataDir>/brain/<conversation-id>/scratch/teamwork_tmp` if that
is not writable), taking both values from your user information, and delete only
that directory before you hand off unless your prompt keeps an output there for
your caller or a verifier.

