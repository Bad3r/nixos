---
name: automation
description: Interactive guide to design, create, verify, and troubleshoot scheduled background automations. Use this skill when the user wants to create an automated or recurring scheduled task (e.g. "summarize my emails every morning", "every Monday send me a to-do list") or diagnose why an existing scheduled automation missed or failed to deliver. Also triggered by the /automation slash command.
metadata:
  icon: schedule
---

# Scheduled Automations

A **scheduled automation** is a background sidecar (`"builtin": "schedule"`)
that runs on a cron schedule and starts a fresh agent conversation (`agentapi
new-conversation`) on each run, or continues its latest conversation when
configured with `--reuse-conversation` after the cron schedule.

This skill is **strictly for scheduled (cron) automations**. Do not use it to
create UI sidecars, continuous generic command/daemon sidecars, or in-turn
timers (use the `schedule` tool instead).

## Quick Start (6-Turn Creation Flow)

1.  **Turn 1 — Cadence**: Ask via `ask_question` (`Hourly`, `Daily`, `Weekly`,
    or `Custom cron schedule`).
2.  **Turn 2 — Time / Day**: Ask for the specific time or day of week
    (`ask_question`).
3.  **Turn 3 — Task Prompt**: Ask what the agent should do on each run and
    refine into a self-contained prompt.
4.  **Turn 4 — Write `sidecar.json` & Highlight Disabled State**: Create
    `<configDir>/sidecars/<sidecar-id>/sidecar.json` with `"builtin":
    "schedule"` and `"args": ["CRON_TZ=<zone> <cron>", "agentapi",
    "new-conversation", "--", "<prompt>"]`. New automations start **DISABLED**;
    surface that prominently on the first line with
    `<automation-card sidecar-id="<sidecar-id>"></automation-card>` on its own
    line (its **Enable** button turns it on in place; clicking the card opens
    its detail page) and ask how to proceed (test run, already enabled, or leave
    disabled).
5.  **Turn 5 — Test Run & Verify Enablement**: Execute the task once if
    requested to record `agent_permissions`, then verify live status via the
    read-only Language Server RPCs (`GetSidecars` / `GetSidecarLogs`) rather
    than reading protected files directly or assuming it was turned on.
6.  **Turn 6 — Ask to Enable**: If the test run succeeded and the automation is
    still disabled, ask the user whether they want to enable it now, then
    re-verify via `GetSidecars` after they click **Enable** on the card (or
    toggle it in the dashboard).

--------------------------------------------------------------------------------

## Interactive Creation Workflow

Guide the user through creating the automation **one step at a time** across
turns. If the user already provided some details in their initial prompt (such
as the schedule or the task), skip the questions already answered and proceed to
the next missing step. If `ask_question` is unavailable (non-interactive or
autonomous run), use sensible defaults for any unspecified schedule details
instead of waiting for replies and skip the test-run prompt below.

### Turn 1: Ask for the Cadence

If the schedule cadence is not yet specified, use the `ask_question` tool to
ask:

-   **Question**: `"What should be the cadence of the automation?"`
-   **Options**:
    -   `Hourly`
    -   `Daily`
    -   `Weekly`
    -   `Custom cron schedule`

Wait for the user's response before moving to the next question.

### Turn 2: Confirm the Specific Time / Day

Based on the chosen cadence, confirm the exact schedule in a follow-up turn
using `ask_question`:

-   **If Daily**: Use `ask_question` to confirm the hour of the day (e.g., `9:00
    AM`, `12:00 PM`, `5:00 PM`; the user can also enter a custom time via the
    built-in write-in option).
-   **If Weekly**: Use `ask_question` to confirm both the day(s) of the week
    (e.g., `Monday`, `Friday`, `Weekdays (Mon–Fri)`) and the hour of the day
    (e.g., `9:00 AM`, `5:00 PM`).
-   **If Hourly**: Default to the top of every hour (`0 * * * *`), or confirm if
    they want a specific minute offset.
-   **If Custom cron schedule**: Ask the user to specify their desired cron
    expression or interval (e.g., `*/30 * * * *` for every 30 minutes).

Wait for the user's response before asking what the task should do.

### Turn 3: Ask What the Task Should Do

Once the schedule is set (and if the task itself has not been described yet),
ask the user in plain text (do **not** use `ask_question` for this open-ended
step):

> *"What would you like the task to do? (For example: 'Summarize my unread
> emails from the last 24 hours and highlight any that need a reply' or 'Check
> my open pull requests and list any with failing checks.')"*

Wait for the user's response.

--------------------------------------------------------------------------------

## Step 4: Create `sidecar.json` & Offer a Test Run to Configure Permissions

### 1. Translate Schedule & Author Self-Contained Run Prompt

-   **Cron schedule**: Standard 5-field cron expression (`minute hour
    day-of-month month day-of-week`) written in the user's local time, always
    prefixed with `CRON_TZ=<IANA zone> ` so it runs in the user's timezone:
    -   Hourly: `CRON_TZ=America/New_York 0 * * * *`
    -   Daily at 9:00 AM: `CRON_TZ=America/New_York 0 9 * * *`
    -   Daily at 5:00 PM: `CRON_TZ=America/New_York 0 17 * * *`
    -   Weekly on Monday at 9:00 AM: `CRON_TZ=America/New_York 0 9 * * 1`
    -   Weekdays at 9:00 AM: `CRON_TZ=America/New_York 0 9 * * 1-5`
-   **Determine the user's timezone** (an IANA name such as `Europe/Zurich`;
    never an abbreviation like `PST` or a raw offset like `+02:00`):
    1.  If the user already stated a timezone or city, use the matching IANA
        zone.
    2.  Otherwise detect the host's timezone (map any OS-specific zone name to
        its IANA equivalent).
    3.  If detection fails and `ask_question` is available, use `ask_question`
        to confirm the user's timezone (offer a few common zones; the user can
        write in their own). If `ask_question` is unavailable, default to `UTC`
        and note the assumed timezone when confirming the schedule.
    4.  If the user supplies a custom cron that already starts with `CRON_TZ=`
        or `TZ=`, keep it as-is and do not add a second prefix.
    5.  When confirming the schedule to the user, state it with the zone and
        qualify it while disabled (e.g., "will run every day at 9:00 AM
        Europe/Zurich time once enabled"). Never claim an automation "is set
        up", "is active", or "will run at X" while it is still disabled.
-   **Self-contained prompt**: By default each scheduled run starts a brand-new
    conversation with no memory of prior runs. Write a clear, self-contained
    prompt stating the data sources, actions, and desired output format.
-   **Same conversation (optional)**: If the user wants every run to land in
    one conversation (e.g. "compare with yesterday"), put
    `"--reuse-conversation"` right after the cron schedule in `args`
    (`["<cron>", "--reuse-conversation", "agentapi", "new-conversation", ...]`).
    Each run then continues the automation's latest unarchived conversation,
    or starts a new one if there is none; `--model` applies to every run. The
    prompt may then refer to previous runs, but should still work on the first
    run.
-   **Expected output (for external deliverables)**: If the automation produces
    an external deliverable (a dated report under a fixed directory, a ledger
    file, a sent message, notification, or email draft), name that one concrete
    expected output in the prompt and mention it when confirming the automation
    so delivery can be verified. For conversation-only automations, the
    Automations dashboard **Runs** entry and its transcript are the expected
    output.

### 2. Announce Automation Creation & Write `<configDir>/sidecars/<sidecar-id>/sidecar.json`

Before calling `write_to_file`, **always output a short message to the user**
stating that you are now creating the **`<display_name>`** automation (do not
mention `sidecar.json` or internal file details to the user). Also set
`toolAction` / `toolSummary` on `write_to_file` to `"Creating <display_name>
automation"`.

Create the configuration file at:

```
<configDir>/sidecars/<sidecar-id>/sidecar.json
```

-   `<configDir>` is the user's `.gemini/config` directory (typically
    `~/.gemini/config`).
-   `<sidecar-id>` is a short, unique `kebab-case` identifier derived from the
    task (e.g., `daily-pr-check`).
-   Choose a clear, human-readable **`display_name`** (e.g., `"Daily PR Status
    Check"`). You MUST tell the user this exact `display_name` when pointing
    them to the Automations dashboard so they know which automation to enable.
-   Use **snake_case** field names only (`restart_policy`, `display_name`,
    `agent_permissions`, `access_grants`, `workspace_uris`).
-   Use lowercase string literals for **`restart_policy`** (`"always"` is
    required for `"builtin": "schedule"` and continuous daemons; `"on-failure"`
    or `"never"` apply only to one-shot `"command"` sidecars) — never proto enum
    names like `"SIDECAR_RESTART_POLICY_ALWAYS"` or `"unless-stopped"`.
-   Never place `sidecar.json` or scripts inside an ephemeral workspace or
    temporary directory, or point symlinks in `~/.gemini/config/` to an
    ephemeral workspace that may later be deleted.

> [!CAUTION] **Never Hallucinate Tools or Permissions**: - Do **NOT** guess or
> invent MCP servers (`mcp(...)`) or CLI commands (`command(...)`) that you have
> not verified exist in the current environment. - Only include an
> `mcp(<server>/<tool>)` grant if `<server>` is actually present in your
> `<mcp_servers>` system prompt block. - Only include a `command(<prefix>)`
> grant if you have verified the binary/subcommand exists (e.g., via an
> available skill or a live test run). - Never use overly generic wildcards
> (`command(*)`, `read_file(*)`, `read_file(/)`, `write_file(*)`, `mcp(*)`,
> `read_url(*)`) or invalid wrapper syntax like `allow(*)`.

#### Example `sidecar.json`

```json
{
  "builtin": "schedule",
  "args": [
    "CRON_TZ=America/New_York 0 9 * * *",
    "agentapi",
    "new-conversation",
    "--",
    "Check open pull requests in the repository and summarize any with failing CI checks or pending review comments."
  ],
  "restart_policy": "always",
  "display_name": "Daily PR Status Check",
  "description": "Every day at 9:00 AM (America/New_York), checks open pull requests and summarizes failing checks or review comments.",
  "agent_permissions": {
    "access_grants": [
      "command(gh pr list)",
      "command(gh pr view)"
    ]
  }
}
```

-   **Exact positional `args` shape**:
    `["<cron>", "agentapi", "new-conversation", "--", "<prompt>"]`. `args[0]`
    **must** be the full cron schedule as a single string, including the
    `CRON_TZ=<zone>` prefix. Nothing may precede it: do **not** omit `args[0]`,
    place the executable at `args[0]`, or pass wrapper flags such as
    `--schedule`, `--cron`, `--command`, or `--prompt`. Put optional
    `--reuse-conversation` immediately after `<cron>`, and optional
    `--model=<name>` after `new-conversation` and before `"--"`.
-   **Model tier (`--model=<name>`)**: `agentapi new-conversation` defaults
    `--model` to `flash` when omitted. Pass `--model=flash_lite` for simple
    checkers, pollers, or lightweight triage and formatting tasks, and reserve
    `--model=pro` for tasks that need deep reasoning.
-   **Conditional pre-gate scripts (polling/gated triggers only)**: Default to
    calling `agentapi new-conversation` directly so the dashboard keeps
    editable **Instructions**. When a polling or calendar-gated job should not
    invoke an LLM on ticks where its trigger condition is closed, point `args`
    at a deterministic gate script that checks the condition first and invokes
    `agentapi new-conversation --model=... -- "..."` only when triggered. As
    detailed in [verifying delivery](references/verifying_delivery.md), custom
    gate scripts switch the dashboard card to a read-only Command view, cause
    `schedule` to ignore `--reuse-conversation`, hide silent zero-exit skips
    from **Runs**, require explicit `sandbox.*` path and host declarations when
    needed on sandboxed Linux hosts, and should be smoke-tested directly only
    for non-destructive gate dry-runs (verify `agentapi`-calling scripts
    end-to-end via dashboard **Run Now** rather than a standalone shell or
    agent command tool).
-   Always use **absolute paths** for any local script arguments in `args`
    (never bare relative filenames like `"watcher.py"` or paths inside ephemeral
    workspaces that may later be deleted).
-   Always include `"--"` immediately before the prompt string in `args` so the
    prompt is cleanly separated from `agentapi new-conversation` flags.

### 3. Surface the Disabled State Prominently & Ask What Next

> [!CAUTION] **DO NOT enable the automation yourself.** Never attempt to modify
> `<configDir>/config.json` to set `"enabled": true`, and never invoke any
> command or RPC (such as `ManageSidecar` or `JetboxWriteState`) to start or
> enable the sidecar. Because the user must opt in to recurring background
> execution, every newly created automation starts **DISABLED** — and users
> routinely miss this unless you make it impossible to overlook.

After writing `sidecar.json`:

1.  **First line of your message (bold, clearly visible)**: Explicitly tell the
    user that **`<display_name>` is created DISABLED and will not run until they
    enable it**, and place `<automation-card sidecar-id="<sidecar-id>"></automation-card>`
    on its own line (raw, not inside backticks). While the automation is off,
    the card shows an **Enable** button that turns it on in place (after the
    same permissions review as the dashboard), and clicking anywhere else on
    the card opens its detail page. Tell the user they can click **Enable** on
    the card, or turn it on in the Automations dashboard (surfaces like the CLI
    or /remote show no Enable button). Example:

    ```markdown
    **<display_name> is created DISABLED and will not run until you enable it.**

    <automation-card sidecar-id="<sidecar-id>"></automation-card>
    ```

2.  **Explain permissions & qualify the schedule**: Note that the automation
    **will run on `<schedule>` once enabled** (never state that it "is active"
    or "will run at X" without "once enabled" while `enabled` is not `true`),
    and that once enabled it runs in a project that inherits global permissions
    and presets while auto-denying all other non-approved commands.

3.  **Proactively ask how to proceed**:
    -   **When `ask_question` is available**: ask a single question combining
        enablement and the optional test run:
        -   **Question**: `"'<display_name>' is created but DISABLED — it won't
            run until you enable it (Enable on its card, or the Automations
            dashboard). What next?"`
        -   **Options**:
            -   `(Recommended) Run a test now to set up permissions, then I'll
                enable it`
            -   `I've enabled it`
            -   `I'll enable it later / leave it disabled for now`
    -   **Non-interactive runs (no `ask_question`)**: skip the question and
        state prominently in your final report that **`<display_name>`**
        (`<sidecar-id>`) is **DISABLED** and will not run until the user enables
        it, followed by
        `<automation-card sidecar-id="<sidecar-id>"></automation-card>` on its
        own line so they can click **Enable** on it (after reviewing its
        permissions) or open its detail page.

### 4. Verify Live Enablement State (Read-Only via LS RPCs — Never Assume)

Whenever the user confirms they enabled the automation (e.g., chose *"I've
enabled it"* or confirmed in a follow-up turn) or
at the end of a test run (Step 5), **query the live state from the Language
Server** instead of assuming it is running.

> [!NOTE] Do **not** read `<configDir>/config.json` or
> `<appDataDir>/sidecar_data/<sidecar-id>/logs/sidecar.log` directly from disk
> — both paths are blocked by hardcoded permission denies in normal sessions,
> and raw `config.json` also misreports plugin-provided automations (whose
> enablement mirrors the parent plugin) and `bypassUserConfig` hosts. Use the
> allowlisted read-only Language Server RPCs below instead.

1.  **Query live status (`GetSidecars`)**: Use `ANTIGRAVITY_LS_ADDRESS` and
    `ANTIGRAVITY_CSRF_TOKEN` from your shell environment (pass `--noproxy '*'`
    so any local HTTP proxy does not block loopback, and `-f` so HTTP errors
    fail clearly instead of looking like empty output). The Language Server runs
    on this machine: if the terminal sandbox blocks a call (connection refused,
    cannot connect, or HTTP 403 / `"Port ... not allowed for HTTP"`), rerun only
    that command outside the sandbox, which may ask the user for approval.

    ```bash
    : "${ANTIGRAVITY_LS_ADDRESS:=localhost:5387}"
    curl --noproxy '*' -sSf -X POST \
      "http://${ANTIGRAVITY_LS_ADDRESS}/exa.language_server_pb.LanguageServerService/GetSidecars" \
      -H "Content-Type: application/json" \
      -H "x-codeium-csrf-token: ${ANTIGRAVITY_CSRF_TOKEN}" \
      -d '{}'
    ```

    The response is JSON (`{"sidecars": [...]}` or `{}` when none are
    registered). If it is large, pipe it to whatever JSON tool is available on
    the host (`python3`, `node`, `jq`, or PowerShell `ConvertFrom-Json` on
    Windows; use `set -o pipefail` when piping in POSIX shells so HTTP failures
    stay non-zero) to extract the entry where `sidecarId == "<sidecar-id>"` and
    inspect `sidecarId`, `userConfig.enabled` (defaulting to `false` when
    omitted), `status`, `startTimeMs`, `lastError`, and `pluginPath`.

    -   `enabled: false` (entry present) means **DISABLED**.
    -   **Missing entry** (HTTP 200, no matching `sidecarId` in `sidecars`) does
        **not** mean the automation is ready to toggle in the dashboard —
        `SidecarManager` tracks every valid discovered sidecar, including
        disabled ones. A missing entry means the Language Server has not scanned
        the new `sidecar.json` yet (it polls roughly every 10 seconds),
        `sidecar.json` failed to parse, `<sidecar-id>` does not match, or the
        files are staged outside `<configDir>/sidecars/`. Verify `sidecar.json`
        or wait ~10s and retry before telling the user to enable it.
    -   If `pluginPath` is non-empty, this automation belongs to a plugin (it is
        not shown in `sidecar://dashboard`; direct the user to manage the parent
        plugin via `[<plugin>](customization://<dir>)` where `<dir>` is the last
        path segment of `pluginPath`).
    -   Always check `enabled` before `status`: an already-enabled sidecar may
        be in `SIDECAR_STATUS_STARTING`, `SIDECAR_STATUS_BACKOFF`, or
        `SIDECAR_STATUS_ERRORED` (with `lastError`).

2.  **Read the active schedule (`GetSidecarLogs`, best-effort)**: When `enabled`
    is `true` and `status` is `SIDECAR_STATUS_RUNNING`, fetch the first frame of
    the server-streaming `GetSidecarLogs` RPC to report the confirmed next run
    time (use `ListSidecarLogFiles` first if you need to check non-default log
    filenames, and retry outside the sandbox if blocked by the terminal
    sandbox):

    -   **Endpoint**: `POST
        http://${ANTIGRAVITY_LS_ADDRESS}/exa.language_server_pb.LanguageServerService/GetSidecarLogs`
        (defaulting to `localhost:5387`, bypassing any HTTP proxy).
    -   **Headers**: `Content-Type: application/connect+json` and
        `x-codeium-csrf-token: ${ANTIGRAVITY_CSRF_TOKEN}`.
    -   **Request / response framing**: Send a 5-byte big-endian Connect
        envelope (`flags = 0x00`, `uint32` byte length) followed by UTF-8 JSON
        `{"sidecarId":"<sidecar-id>","tailLines":50}`. Read the first 5-byte
        response header + `length` bytes and close the connection immediately
        (the stream stays open waiting for new lines). If `flags & 0x02`, the
        frame is an error payload; otherwise parse `logs` from the JSON object.
    -   **Runtime**: Use whichever scripting runtime is available on the host
        (`python3`, `node`, or PowerShell on Windows — do not assume `python3`
        is installed). For example, when `python3` is available:

        ```bash
        python3 - "<sidecar-id>" <<'PY'
        import json, os, struct, sys, urllib.request
        addr = os.environ.get("ANTIGRAVITY_LS_ADDRESS") or "localhost:5387"
        csrf = os.environ.get("ANTIGRAVITY_CSRF_TOKEN", "")
        sid = sys.argv[1]
        body = json.dumps({"sidecarId": sid, "tailLines": 50}).encode("utf-8")
        frame = struct.pack(">BI", 0, len(body)) + body
        req = urllib.request.Request(
            f"http://{addr}/exa.language_server_pb.LanguageServerService/GetSidecarLogs",
            data=frame,
            headers={"Content-Type": "application/connect+json", "x-codeium-csrf-token": csrf},
            method="POST",
        )
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with opener.open(req, timeout=5) as resp:
          hdr = resp.read(5)
          if len(hdr) < 5:
            raise SystemExit("GetSidecarLogs: empty or truncated frame header")
          flags, length = struct.unpack(">BI", hdr)
          if flags & 0x02:
            raise SystemExit(f"GetSidecarLogs error frame: {resp.read(length).decode('utf-8', 'replace')}")
          logs = json.loads(resp.read(length)).get("logs", "")
        marker = f'=== sidecar "{sid}" started at '
        idx = logs.rfind(marker)
        tail = logs[idx:] if idx != -1 else logs
        for line in tail.splitlines():
          if any(k in line for k in (marker, "Scheduler started", "Next execution scheduled", "Failed to parse", "[sidecar]")):
            print(line)
        PY
        ```

    -   If neither `python3`, `node`, nor PowerShell is available (or the
        streaming call fails), do not block: confirm `enabled: true` and
        `SIDECAR_STATUS_RUNNING` from `GetSidecars` alone and note that the
        exact next run time from scheduler logs could not be read.

    Always anchor to lines **after the latest `=== sidecar "<sidecar-id>"
    started at ... ===` banner** so an older disable → edit → re-enable run's
    log lines cannot be mistaken for the current schedule, and report the
    **absolute `at <timestamp> UTC` value** (converted to the user's zone if
    helpful) rather than the relative `in ...` duration, which is relative to
    the log line's timestamp.

3.  **Report plainly (branch on `enabled` first)**:
    -   **If `enabled: true`**:
        -   `SIDECAR_STATUS_RUNNING`: confirm **`<display_name>`** is
            **enabled** and report the confirmed next run time from after the
            latest start banner (or note if the scheduler has not logged `Next
            execution scheduled` yet).
        -   `SIDECAR_STATUS_STARTING` or `SIDECAR_STATUS_BACKOFF`: confirm
            **`<display_name>`** is **enabled** and starting (or retrying —
            include `lastError` if non-empty); do not treat it as disabled or
            ask the user to enable it.
        -   `SIDECAR_STATUS_ERRORED`: report that **`<display_name>`** is
            **enabled** but errored, show `lastError` plainly, and fix the
            schedule/config before expecting runs (do not ask the user to enable
            it).
    -   **If `enabled: false`**: state plainly that **`<display_name>` is still
        DISABLED** and will not run until enabled, and emit
        `<automation-card sidecar-id="<sidecar-id>"></automation-card>` on its
        own line **once** (or `[<plugin>](customization://<dir>)` if `pluginPath`
        is non-empty; do not nag repeatedly on subsequent turns if the user
        leaves it disabled).
    -   **If entry is missing** (HTTP 200, no matching `sidecarId`): note that
        the Language Server has not discovered `<sidecar-id>` yet; check that
        `<configDir>/sidecars/<sidecar-id>/sidecar.json` is valid JSON or wait
        ~10s for the scan loop and re-check.
    -   **If Language Server RPCs fail or are unavailable** (after retrying
        outside the sandbox if blocked): say you could not verify live status
        and emit `<automation-card sidecar-id="<sidecar-id>"></automation-card>`
        on its own line so the user can check it directly.

--------------------------------------------------------------------------------

## Step 5: If the User Chooses to Test-Run the Task Now

When the user agrees to a test run:

1.  **Execute the task once in the current conversation**:
    -   Search for and read any relevant skills (`skill_search` / `view_file` on
        `SKILL.md`) or check available `<mcp_servers>` needed to fulfill the
        task.
    -   Run the actual commands, file reads/writes, URL fetches, or MCP tools to
        perform the task once.
    -   If the required tool/integration does not exist or needs
        authentication/setup, inform the user clearly so they know what is
        missing before enabling the automation.
2.  **Update `sidecar.json` with the exact verified permissions**:
    -   Record every permission grant actually required during the test run,
        scoped as succinctly as possible in `agent_permissions`:
        -   **`workspace_uris`**: `["file:///absolute/path/to/dir"]` if the task
            needed read+write access to a workspace folder.
        -   **`access_grants`**:
            -   `command(<binary_and_subcommand>)` — e.g., `command(gh pr list)`
                (never `command(*)`).
            -   `read_file(<absolute_path>)` — e.g.,
                `read_file(/Users/alice/notes)` (never `read_file(*)` or
                `read_file(/)`).
            -   `write_file(<absolute_path>)` — e.g.,
                `write_file(/Users/alice/digests)` (never `write_file(*)` or
                `write_file(/)`).
            -   `mcp(<server_name>/<tool_name>)` — e.g.,
                `mcp(github/list_issues)` (only for real MCP tools actually
                called; never `mcp(*)`).
            -   `read_url(<domain>)` / `execute_url(<domain>)` — e.g.,
                `read_url(github.com)` (never `read_url(*)`).
    -   Also update the prompt in `args` if the test run revealed specific skill
        paths or CLI flags that will help future scheduled runs succeed reliably
        using those exact granted commands.
3.  **Re-check live enablement & final confirmation**:
    -   Summarize the verified permissions added to **`<display_name>`**
        (`<sidecar-id>`).
    -   Run the read-only **Step 4.4** check (`GetSidecars` + `GetSidecarLogs`)
        and branch on `enabled` first:
        -   If **`enabled: true`**: report per **Step 4.4.3** and do not ask to
            enable.
        -   If **`enabled: false`** (or live status unavailable) and the test
            run **succeeded**: go to **Step 6** and ask whether to enable it
            now. (If the `GetSidecars` entry is missing on HTTP 200, first check
            `sidecar.json` / wait ~10s for discovery so it appears in the
            dashboard.)
        -   If **`enabled: false`** and the test run **failed or was blocked**
            (missing tool, auth, or auto-denied permission): state plainly what
            is missing, that **`<display_name>` is still DISABLED**, and that it
            should not be enabled until the problem is fixed. Do not ask to
            enable.

--------------------------------------------------------------------------------

## Step 6: Ask to Enable After a Verified Test Run

Enter this step only from **Step 5.3** when the test run **completed
successfully** (the task produced its expected output, with no auto-denied or
missing permissions), `sidecar.json` now records the verified
`agent_permissions`, and the Step 5.3 live check confirmed `enabled: false` (or
live status could not be verified). Do not repeat `GetSidecars` unless a user
turn occurred since Step 5.3.

1.  **Ask whether to enable now** (when `ask_question` is available):
    -   **Question**: `"The test run of '<display_name>' succeeded and its
        permissions are recorded. Would you like to enable it now so it runs
        <schedule>?"`
    -   **Options**:
        -   `(Recommended) Yes, I'll enable it now (card or dashboard)`
        -   `Not yet, leave it disabled`
2.  **If yes**: you still must not enable it yourself. Emit
    `<automation-card sidecar-id="<sidecar-id>"></automation-card>` on its own
    line so the user can click its **Enable** button (or open the automation's
    detail page and toggle it on). When the user replies that they have enabled
    it, re-run the **Step 4.4**
    check and report the real state per **Step 4.4.3** (do not nag repeatedly if
    still disabled).
3.  **If not yet**: confirm that **`<display_name>` stays DISABLED** and will
    run on `<schedule>` once enabled. Don't ask again in later turns unless the
    user brings it up.
4.  **Non-interactive runs** (no `ask_question`): end the report with
    "Test run passed. **`<display_name>` is DISABLED**. Enable it (on its card
    or in the Automations dashboard) to start the schedule.", followed by
    `<automation-card sidecar-id="<sidecar-id>"></automation-card>` on its own
    line.

--------------------------------------------------------------------------------

## Step 7: Verify & Troubleshoot Delivery

The scheduler only records whether the launched command exited 0; it never
verifies that the automation produced its output. `agentapi new-conversation`
(and the `agentapi send-message --as-user` that `schedule` substitutes when
`args` includes `--reuse-conversation` right after `args[0]`) exits 0 as soon as
the run is enqueued, so `Command completed successfully` in the scheduler log
means a run was triggered, not that the agent finished or delivered.

When verifying whether an automation is running or diagnosing a missed run,
follow this order:

1.  **Enablement & live status first (#1 cause of missed runs)**: Query
    `GetSidecars` (Step 4.4, read-only; never edit `config.json` or call
    `ManageSidecar`) to check `userConfig.enabled`, `status`, `lastError`, and
    `pluginPath`. New automations start disabled, so `enabled: false` is the
    most common reason an automation never fires. If `enabled: false`, report
    that it is **DISABLED**, do not claim it is running, and emit
    `<automation-card sidecar-id="<sidecar-id>"></automation-card>` on its own
    line (or `[<plugin>](customization://<dir>)` when `pluginPath` is
    non-empty). If the `GetSidecars` entry is missing on HTTP
    200, check whether `sidecar.json` is invalid or outside
    `<configDir>/sidecars/` rather than assuming it is disabled in the
    dashboard. When diagnosing offline or staged files outside
    `<configDir>/sidecars/` (even when a Language Server is running), skip
    `GetSidecars` and proceed directly to the available deliverable, `events/`,
    and `logs/` signals below rather than treating a missing `GetSidecars` entry
    as proof the automation is disabled.
2.  **Expected output freshness**: Check the newest expected deliverable (or
    **Runs** in the Automations dashboard for conversation-only automations)
    against the cadence.
3.  **Dashboard Runs & transcript**: Check **Runs** via `GetSidecarEvents` (or
    in the Automations dashboard, backed by
    `<appDataDir>/sidecar_data/<sidecar-id>/events/`) to confirm whether a
    conversation spawned, and open its transcript to spot auto-denied
    permissions or wrong output paths. (`<appDataDir>` is the App Data Directory
    given in your system prompt; never guess a product-specific folder.)
4.  **Scheduler logs**: Query `ListSidecarLogFiles` and `GetSidecarLogs` (Step
    4.4; backed by `<appDataDir>/sidecar_data/<sidecar-id>/logs/`, where the
    rolling log is `sidecar.log` or the active replica log file and **Run Now**
    writes `<timestamp>_manual.log`). Anchor schedule inspection to lines after
    the latest `=== sidecar "<sidecar-id>" started at ... ===` banner (`Scheduler
    started` and the absolute `at <timestamp> UTC` in `Next execution scheduled`).
5.  **Direct wrapper check**: Keep creation `args` on `agentapi
    new-conversation` directly (with optional `--reuse-conversation`) so the
    dashboard keeps editable Instructions; if `args` launches a custom wrapper
    or gate script, smoke-test it directly.

For wrapper smoke tests, a lightweight freshness check, and a miss diagnosis
table, see [verifying delivery](references/verifying_delivery.md).
