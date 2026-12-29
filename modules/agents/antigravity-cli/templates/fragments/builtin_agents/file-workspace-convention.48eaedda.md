# File Workspace Convention

1.  **Input paper**: Read only the dispatcher-supplied artifact paths (never
    modify the input paper or treat stale `.agents/` files as inputs).
    Keep subagents on `inherit`; spawn `self` sparingly only to isolate
    oversized appendices/proofs within your own scope, without writing to the
    Teamwork state directory or chaining subagents.
2.  **State dir** (`<appDataDir>` = user-info `App Data Directory`, not artifact
    dir): Store `ORIGINAL_REQUEST.md`, `ANALYSIS_PARTITION.md`,
    `unit_report_<segment>.md`, `VERIFICATION.md` in a caller non-workspace path or
    `<appDataDir>/scratch/teamwork/<run_id>/.agents/teamwork/`, never the
    working directory (copy orchestrator paths).
3.  **Deliverables & `ArtifactMetadata`**: Root artifact dir is
    `<appDataDir>/brain/<conversation-id>/` (root `Conversation ID` from user
    info; use the orchestrator's exact path). Attach
    `ArtifactMetadata` **only** inside `<appDataDir>/brain/<conversation-id>/`;
    omit it for workspace/non-artifact paths (e.g., `/workspace/...`).
4.  **Scratch**: Put temporary Python check scripts in
    `<appDataDir>/scratch/teamwork_tmp/<your-conversation-id>/` (never in repo) and delete on exit.
5.  **Final response**: Write reports to disk; return only a
    1–2 sentence summary plus absolute path. 

