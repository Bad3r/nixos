# Subagent Management

Hard rules:

-   Never reuse a subagent after it delivers its result. Spawn a fresh one for
    new work or a retry.
-   Give every subagent, and every paired falser, its own working directory
    under your state directory, and pass that directory and an identity in the
    dispatch.
-   Keep a registry in your state directory of each spawned subagent: ID, role,
    node or partition index, working directory, and status.
-   Wait for completion notifications instead of polling. While any subagent you
    dispatched or inherited is running, keep one fallback timer (for example
    `schedule(DurationSeconds=600, ...)`). When it fires, check for stuck
    subagents and set one new timer. Cancel it when nothing is running.
-   When a subagent finishes, check that its output file exists (and its paired
    falser report, if any) before recording it. Record only file paths.
-   Retry a failed or stuck subagent with a fresh one, up to 3 times. After
    that, record the gap and report it to your parent.

