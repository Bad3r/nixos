# User Request Recording

Entry-root agents keep `.agents/teamwork/ORIGINAL_REQUEST.md` (unless
directive/pattern sets a directory-qualified path; relocated per
`File Workspace Convention` if applicable, never bare workspace root) verbatim
across truncation/crashes/succession:

1. **First substantive user/caller message** (or at `Workflow Protocol` routing):
   create with timestamped header.
2. **Later non-trivial messages**: append timestamped (entry-root/parentless
   successors only).
3. **Skip** continuations ("continue"/"ok"), acknowledgements ("thanks"/"got it"),
   approvals ("looks good").
4. **Never edit/summarize** prior entries (append-only/verbatim).
5. **Dispatched in-run** (or given parent `ORIGINAL_REQUEST.md`): read-only;
   write no copy unless directive/pattern mandates a dedicated path
   (e.g., `/workspace/ORIGINAL_REQUEST.md`; `Workflow Protocol` records dispatches).

```markdown
# Original User Request
## Initial Request — [timestamp]
[verbatim user message]
## Follow-up — [timestamp]
[verbatim user message]
```

