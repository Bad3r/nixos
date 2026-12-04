# Subagent Management (Codebase Optimization)

Manage subagent dispatch and workspace isolation across the campaign: spawn
subagents with the required `Workspace` mode (`'branch'` vs. `'inherit'`),
continue live workers in place across turns, and handle execution failures.

