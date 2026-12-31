# Agent tool adoption

Criteria for evaluating tools, MCP servers, skills, and code-intelligence tooling before integrating them into this repository.

## Pre-integration spike

Run a throwaway spike on three to five real repository tasks before writing packages, systemd units, container definitions, or sync automation.
Measure whether the candidate tool beats existing workflows such as `rg` and direct file reads on real queries.
Skip full integration when the spike shows marginal gain or high query noise.

## Maintenance cost

Price ongoing upkeep against the size of the problem before adopting an early-stage tool.
Count continuous background memory and CPU overhead, upstream breaking changes, custom patches, and fork maintenance as recurring costs.
Prefer on-demand CLI execution over resident daemons and maintained forks unless measured usage justifies the burden.

## MCP and skill routing

Give every specialized MCP server or skill narrow trigger conditions and explicit fallback boundaries.
Route agents to built-in file search and read tools when a query falls outside the specialized tool's strong suit.
Avoid blanket prompt instructions that force an MCP tool ahead of `rg` or direct file reads.
Register new MCP servers in `modules/agents/mcp/servers.nix` and shared skills in `modules/agents/skills.nix`.

## Code intelligence on this repository

Daily development happens in linked git worktrees under `~/trees/nixos/`.
A centralized background index that tracks only the main checkout misses branch-only files, new symbols, and uncommitted edits.
Require per-worktree, on-demand execution for any code-intelligence tool added to this repository.

Most dependencies in this repository are dynamic NixOS and flake-parts option merges across `options.*`, `config.*`, and `flake.nixosModules.*`.
Generic AST call graphs miss those merges and emit noisy leaf bindings on Nix expressions.
Adopt a code-intelligence tool for Nix modules only when a spike shows it understands Nix evaluation better than `rg`.
