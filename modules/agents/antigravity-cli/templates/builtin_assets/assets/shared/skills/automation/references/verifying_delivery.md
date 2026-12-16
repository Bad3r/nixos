# Verifying That a Scheduled Automation Actually Delivered

The scheduler only knows whether the command it launched **exited 0**. It does
not know whether the automation produced the report, file, or message the user
is waiting for. This reference explains why `Command completed successfully` is
not proof of delivery and how to catch silent misses.

## Observable verification flow

Check signals in this order whenever an automation misses or needs verification:

1.  **Enablement & live status (`GetSidecars` RPC)**: Query the Language
    Server's read-only `GetSidecars` RPC first (see Step 4.4 in `SKILL.md`,
    including retrying outside the terminal sandbox if loopback is blocked;
    never read or edit `<configDir>/config.json` directly, as it is blocked by
    hardcoded permission denies and misreports plugin-provided automations and
    `bypassUserConfig` hosts). Check `userConfig.enabled`, `status`,
    `lastError`, and `pluginPath`: new automations start disabled, so
    `enabled: false` is the most common reason an automation never fires
    (whereas a missing `GetSidecars` entry on HTTP 200 means the sidecar was not
    discovered or failed to parse). When diagnosing offline or staged files
    outside `<configDir>/sidecars/` (even when a Language Server is running),
    skip `GetSidecars` and proceed directly to the available deliverable,
    `events/`, and `logs/` signals below.
2.  **Expected output freshness**: Whatever the prompt was asked to produce (a
    dated report file, an updated JSON ledger, a sent message, a notification,
    or an email draft), or **Runs** and its transcript for conversation-only
    automations. This—not the scheduler log—is the signal that matters.
3.  **Automations dashboard Runs & transcript** (via the read-only
    `GetSidecarEvents` RPC, or in the dashboard, backed by
    `<appDataDir>/sidecar_data/<sidecar-id>/events/`, where `<appDataDir>` is
    the App Data Directory given in your system prompt—never guess a
    product-specific folder; direct disk reads under `<appDataDir>` are blocked
    in normal sessions): Each `agentapi` invocation that reaches the server
    records a run entry (or `Failed: ...` on server or flag errors). Checking
    **Runs** separates a wrapper that exited 0 without calling `agentapi` (or a
    run launched in a stripped environment lacking the scheduler's injected
    server address, auth token, and source metadata) from a spawned
    conversation. Because unattended automations auto-deny unapproved tools and
    finish with outcome `ok` (shown as the conversation title or `Completed`,
    or `Ran` before the summary loads) rather than pausing on `Waiting for
    your input`, open the transcript when output is missing to inspect denied
    tools or output paths.
4.  **Scheduler logs** (via `ListSidecarLogFiles` and `GetSidecarLogs` RPCs,
    backed by `<appDataDir>/sidecar_data/<sidecar-id>/logs/`): Check
    `sidecar.log`, or the active log file on multi-replica hosts (rotated files
    sit next to it; `[schedule]` timestamps are UTC while the start banner uses
    RFC3339 local time). Anchor schedule checks to lines **after the latest
    `=== sidecar "<id>" started at ... ===` banner** so prior disable/re-enable
    cycles are not mistaken for the current run, and use the absolute `at
    <timestamp> UTC` value in `Next execution scheduled in ... (at <timestamp>
    UTC)` rather than the relative `in ...` duration. Each tick logs
    `Triggering command: ...`, `Next execution scheduled in ...`, and either
    `Command completed successfully` or `Command failed: ...` (fast-exiting
    commands can log completion before the next-execution line). Triggering
    **Run Now** from the **Automations** dashboard (when the automation is
    enabled) runs once inside the automation's own project and environment and
    writes `<timestamp>_manual.log` (local time) in the same `logs/` directory
    (note: **Run Now** skips cron schedule parsing and overlap checks, so still
    check the rolling scheduler log for parse or overlap errors).
5.  **Direct wrapper check**: If `args` launches a custom wrapper or gate script
    instead of `agentapi` directly, smoke-test it directly (see below).

## Why exit code 0 is not delivery

-   The `schedule` sidecar (`"builtin": "schedule"`) logs
    `Command completed successfully` whenever the launched command returns a
    zero exit status, and `Command failed: ...` only on a non-zero status or
    launch error. Nothing inspects the command's output.
-   `agentapi new-conversation` (and the `agentapi send-message --as-user` that
    `schedule` substitutes when `"args"` includes `"--reuse-conversation"` right
    after `args[0]`) returns as soon as the message is enqueued. A zero exit
    means a conversation run was started or queued, not that the agent finished
    its task, wrote its output, or sent its notification.
-   If `args` points at a custom wrapper or gate script (anything other than
    `agentapi new-conversation` directly, or `--reuse-conversation` followed by
    `agentapi new-conversation`), two things happen: the **Automations**
    dashboard switches from editable Instructions to a read-only Command card,
    and any bug that makes the wrapper exit 0 without running `agentapi` is
    invisible to the scheduler. Common causes of a silent zero exit include a
    gate script exiting 0 when its condition is closed, or literal `\n` escapes
    written after a regular `#` comment line (or when invoked via an explicit
    shell interpreter) turning the command into a comment. By contrast, a
    literal `\n` escape on a POSIX `#!` script header fails direct launch and
    logs `Command failed: ...`.

## Smoke-test every wrapper before trusting it

When `args` launches a custom wrapper or gate script instead of `agentapi`
directly (if `--reuse-conversation` is present after `args[0]`, `schedule` logs
a note and ignores it unless the command is `agentapi new-conversation`):

1.  **Inspect the wrapper type, safety, & working directory**: Read the
    wrapper's commands to verify it has no unintended destructive side effects
    and identify its type: a pass-through wrapper forwards supplied arguments to
    the target command (e.g., `exec "$@"` on POSIX or argument forwarding in a
    script), a fixed wrapper hardcodes its own command, and a gate script exits
    0 silently when its gate condition is closed. The sidecar manager launches
    commands with working directory `<configDir>/sidecars/<sidecar-id>/`, so
    relative paths in `args` or wrappers resolve there rather than in your repo
    or home directory. Step 3 applies to pass-through wrappers and gate scripts;
    for fixed wrappers without a gate, run Step 2 and then Step 4.
2.  **Inspect the file for literal escapes or bad line endings**: Check raw file
    bytes or line endings (in your file viewer or an available runtime) to
    confirm real line breaks rather than literal `\n` escapes or mismatched line
    endings (such as CRLF on a POSIX `#!` script header).
3.  **Test direct execution matching the scheduler**: `schedule` launches
    commands directly rather than through a shell, so invoking a wrapper through
    an explicit shell interpreter masks missing executable permissions or a
    broken script header (and scripts without direct OS execution support, such
    as `.py` on Windows, need an explicit interpreter in `args`). Once Step 1
    confirms the wrapper is non-destructive, invoke it directly instead:
    -   Pass-through wrapper (verified in Step 1 to forward arguments):
        `<wrapper> echo WRAPPER_OK` must print `WRAPPER_OK` and exit 0; silent
        exit 0 means the wrapper swallowed the command.
    -   Gate script: smoke-test the open path with the gate condition satisfied
        (pass-through gate: `<wrapper> echo WRAPPER_OK`; hardcoded gate: a
        dry-run or non-destructive condition check), since silent exit 0 is
        expected when a gate is closed.
4.  **Verify end-to-end execution**:
    -   **Non-`agentapi` wrapper** (standalone script): once verified
        non-destructive in Step 1, run `<wrapper>` directly once and verify its
        expected output appears.
    -   **`agentapi`-calling wrapper**: do **not** run it from a standalone
        shell (lacks `PATH` and the scheduler's injected server address, auth
        token, and source metadata environment variables) or from an agent's
        command tool (inherits the caller's project/permissions and skips
        `events/`). Instead, ask the user to enable the automation in the
        **Automations** dashboard and trigger **Run Now**, then verify **Runs**,
        `<timestamp>_manual.log`, and the expected output.

## Name an expected output and check its freshness

When creating or test-running an automation, record what proves a run delivered
and how old it may be:

-   A dated report: newest file under `<output_dir>/` must be younger than the
    cadence plus a grace period (daily: `<= 30h`; weekly: `<= 8d`).
-   A ledger or JSON file: its modification time must move after each run.
-   A notification or sent message: the sending tool's exit status and the
    message ID it outputs.
-   A conversation-only automation: the **Runs** list and its latest transcript.

A zero-token freshness check (for example in Python) can compare the newest
expected output against the cadence:

```python
import glob, os, sys, time

EXPECTED = {  # sidecar-id -> (glob of expected output, max age in hours)
    "daily-pr-check": ("<output_dir>/*.md", 30),
}


def newest_age_h(pattern):
  files = glob.glob(os.path.expanduser(pattern))  # glob never expands "~"
  if not files:
    return None  # directory missing or never written: treat as stale
  return (time.time() - max(map(os.path.getmtime, files))) / 3600


stale = []
for name, (pattern, max_h) in EXPECTED.items():
  age = newest_age_h(pattern)
  if age is None or age > max_h:
    print(f"{name}: no output newer than {max_h}h (age={age})")
    stale.append(name)
if stale:
  # sys.exit(1) only alerts under an external monitor/cron watching exit codes.
  # Under "builtin": "schedule", the scheduler only logs to logs/ and writes
  # nothing to events/ ("No runs yet", no error badge). To alert from a
  # schedule sidecar, emit a notification here (e.g., via a messaging
  # CLI/webhook or an alert-only `agentapi` call).
  sys.exit(1)
```

For manual reruns of the target automation, always have the user enable it and
use **Run Now** in the **Automations** dashboard so it executes inside the
automation's own project, permissions, and Language Server environment.

> [!NOTE]
> **Sandboxed hosts (Linux when sandboxing is enabled)**: Sidecars deny home
> directories and outbound network by default, and mount the sidecar's own
> directory read-only. Declare specific absolute `sandbox.read_only_paths` (for
> reading scripts or outputs), `sandbox.read_write_paths` (if a standalone
> script writes outside its data directory), and `sandbox.allowed_http_hosts`
> in `sidecar.json` when needed—never `~`, and never in or above `<appDataDir>`
> or `<configDir>` (grant a specific subdirectory such as `<output_dir>`, not
> the whole home directory). Spawned `agentapi` conversations use
> `agent_permissions` rather than sidecar `sandbox.*` settings. Sandbox denial
> lines appear **below** the command exit line in `<timestamp>_manual.log` (and
> in the rolling scheduler log under `logs/` only after stop/restart).

## Reading a miss

<!-- mdformat off(prevent table wrapping) -->

Observation                                                                | Likely cause                                                                                                               | Fix
:------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------- | :--
`Triggering command` + `Command completed successfully`, no new output | Wrapper/gate exited 0 without calling `agentapi`, or spawned conversation hit auto-denied permissions or wrong output path | Check **Runs** (`events/`) for a run entry (or `Failed: ...`), smoke-test any wrapper, and inspect the spawned transcript
`Command failed: ...`                                                     | Wrapper, script header, sandbox denial, or `agentapi` (pre-client, flag, or server error) returned non-zero                | Read the lines above it in the scheduler log under `logs/` (or `<timestamp>_manual.log` for **Run Now**; check below the exit line for sandbox denials per the note above), check **Runs** (`Failed: ...`), and use **Run Now** rather than a stripped shell lacking injected server/auth/metadata environment variables
No `Triggering command` line at the expected time                          | Sidecar disabled (most common for newly created automations), invalid schedule/startup failure, jitter offset, Language Server downtime/restart (skips missed ticks), or machine sleep (collapses missed ticks into one catch-up run shortly after wake) | First check `GetSidecars` (`userConfig.enabled`, `status`, `lastError`, `pluginPath`); if disabled, surface `[Open Automations Dashboard](sidecar://dashboard)` with the exact `display_name` (or `[<plugin>](customization://<dir>)` when `pluginPath` is set). Otherwise inspect `GetSidecarLogs` after the latest `=== sidecar "<id>" started at ... ===` banner for `Failed to parse schedule`, `[sidecar]`, `Calculated jitter:`, `Scheduler started`, and the absolute `at <timestamp> UTC` in `Next execution scheduled` (`Shutting down` only logs on graceful signal exit)
`Previous command execution still running, skipping overlap`               | Earlier run never exited                                                                                                   | Find and stop the unresponsive process, then shorten the task or raise the cadence

<!-- mdformat on -->
