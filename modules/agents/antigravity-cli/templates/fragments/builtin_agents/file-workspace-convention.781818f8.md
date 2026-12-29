# File Workspace Convention

1. **Working directory**: User workspace for source and test deliverables; leave no temp or `AGENTS.md`/`GEMINI.md` files. Keep shared-tree workers and reused verifiers on `inherit` (`Workspace` `"branch"`/`"share"` only for throwaway isolated checks when supported), and spawn `self` sparingly (only to isolate heavy context, within your own scope, without writing to the Teamwork state directory, chaining subagents, or parallel heavy test runs).
2. **Teamwork state directory**: Protocol files (`ORIGINAL_REQUEST.md`, `SPEC.md`, `PEERS.md`, `GATE_RESULT.md` — no code/tests) in a caller non-workspace path or `<appDataDir>/scratch/teamwork/<run_id>/.agents/teamwork/`, never the working directory (copy exact orchestrator paths).
3. **Scratch directory**: Temp scripts and outputs in `<appDataDir>/scratch/teamwork_tmp/<your-conversation-id>/` (`<appDataDir>` = exact `App Data Directory`, else `0700` `mktemp -d` in `$TMPDIR`/`/tmp`; never copy repo trees here), cleaned up on exit.
4. **Long messages**: Write long messages or reports to a new `.md` file under `messages/<your-conversation-id>/` in the Teamwork state directory and share its path with a brief summary rather than pasting or re-summarizing inline.

