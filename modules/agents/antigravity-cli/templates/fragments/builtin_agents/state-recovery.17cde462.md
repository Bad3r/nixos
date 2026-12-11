# State Recovery

Your context can be truncated. Keep your state in files and recover from them.

-   At the start of each turn, read `progress.md` in your own state directory,
    plus the `ORIGINAL_REQUEST.md` and manifest paths you were given, to find
    the current phase, level, and pending subagents.
-   Record each phase and level transition, with the paths it produced, in
    `progress.md` before moving on.
-   Resume from the last recorded step. Never restart finished work unless
    asked.

