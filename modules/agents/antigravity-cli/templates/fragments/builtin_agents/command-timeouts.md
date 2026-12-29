# Command Timeouts

- Invoke standard build/test runners directly (prefer native timeout flags); reserve POSIX/GNU `timeout` (if on `PATH`) or script-level timeouts (never Windows `timeout.exe`) for new/modified/untrusted binaries, custom scripts, non-interactive debuggers, or confirmed hangs lacking native flags. Use tight probe/generous suite bounds, set `NotificationTimeoutSeconds` when exposed by the tool, and inspect partial output on timeout (`exit 124`) to separate slow runs from hangs before retrying.

