# Reference

Quick reference for validation, introspection, tooling, and terminology.

## Validation

Run the following before every push:

```bash
nix run .#treefmt -- .
nix develop -c prek run --all-files --hook-stage manual
nix flake check --accept-flake-config --no-build --offline
```

Flake commands take the bare `.` ref in every checkout, linked worktrees included.
The `git+file` fetcher reads tracked files only.
Stage a new file, or mark it with `git add -N`, before a flake command evaluates it.
A flake command on a dirty tree needs `secrets/` initialized, which the `post-checkout` hook normally does.
Otherwise Nix fails with `Failed to fetch git repository '…/secrets'`; run `git submodule update --init secrets` to recover.
`nix run .#treefmt -- <file>` formats a single file.

### Credential Scanning

Manual pre-commit checks scan changed files, including staged versions, unstaged changes, and untracked files that Git does not ignore.
Each initialized submodule receives the same changed-file scan with its assigned ruleset.
Unchanged files and repository history are excluded, even with `prek run --all-files --hook-stage manual`.

At `pre-push`, `hook-gitleaks` scopes to every local branch and tag not
already reachable from the push destination's remote-tracking refs, using the
pair pre-commit reports in `PRE_COMMIT_FROM_REF` and `PRE_COMMIT_TO_REF` as a
second exclusion for the pushed ref, and each gitlink to the commits its pointer
newly reaches across that same set, so a push does not re-read history it has
already published and a second pushed ref is not left unscanned. Every reduced
scope is named in the hook's own output.
Submodule push scans inspect unique changed file contents across those commits without parsing patches, including versions later replaced or deleted.
Manual and push scans skip binary content in `secrets`, detected by a NUL byte in the first 8,000 bytes.
The full-history audit also disables Git's text conversion and forced text diffs so binary patches are excluded.

On a pull request, `.github/workflows/check.yml` passes `--range origin/main HEAD`, which scans only the commits that `main` lacks.
A pull request that changes `.gitleaks/`, `flake.lock` or the hook gets the full sweep, since it can change the verdict on old commits.
The full sweep runs without arguments or push variables, as on each push to `main` and with this command:

```bash
nix run .#hook-gitleaks
```

A shallow clone is refused rather than reported clean, so run this against a
complete history. Suppression goes through `.gitleaks/baseline.json`, whose
entries the hook announces whenever they filter a pass;
`.gitleaksignore` is refused outright, since it filters findings with no
review and cannot be turned off.

### Workflow Security

The `zizmor` hook audits every workflow and composite action under `.github/` when a commit changes one of them or `.github/zizmor.yml`.
At commit time it runs online, which also checks the pinned actions for known vulnerabilities and for commits that exist only in a fork.
The hook takes the token from `GH_TOKEN`, `GITHUB_TOKEN`, `ZIZMOR_GITHUB_TOKEN`, or `gh auth token`.
It fails without a token or without access to GitHub.
The manual run, which `build.sh` uses, runs `zizmor-offline` instead, so a deploy needs neither.
The commit hook and `.github/workflows/check.yml` use the `pedantic` persona.
`zizmor-offline` keeps the default one, because a pedantic finding must not stop a deploy.
This command reproduces the CI run:

```bash
GH_TOKEN=$(gh auth token) nix develop -c zizmor --persona=pedantic --strict-collection .
```

Suppress a finding with a `# zizmor: ignore[<audit>]` comment on its line, and give the reason in a comment above it.
For `dangerous-triggers`, add a `<file>:<line>` rule to `.github/zizmor.yml` instead, because an inline comment covers every trigger of the workflow.
That file also holds the audits that do not fit this repository.

### Individual Commands

| Command                                                      | Purpose                                                                          |
| ------------------------------------------------------------ | -------------------------------------------------------------------------------- |
| `nix run .#treefmt -- .`                                     | Format all Nix files                                                             |
| `nix develop -c prek run --all-files --hook-stage manual`    | Run git hooks (treefmt, deadnix, statix, typos, rumdl, gitleaks, zizmor-offline) |
| `nix run .#hook-gitleaks`                                    | Sweep the full history for credentials, as CI does on `main`                     |
| `nix flake check --accept-flake-config`                      | Full flake validation (with builds/checks)                                       |
| `nix flake check --accept-flake-config --no-build --offline` | Fast offline evaluation-only check                                               |

### Build Commands

| Command                                                                                    | Purpose                                               |
| ------------------------------------------------------------------------------------------ | ----------------------------------------------------- |
| `nix build ".#nixosConfigurations.<host>.config.system.build.toplevel"`                    | Build any host closure (substitute `<host>`)          |
| `nix eval --accept-flake-config --json ".#nixosConfigurations" --apply builtins.attrNames` | List the host names available in the current checkout |
| `./build.sh`                                                                               | Full validation + deployment                          |
| `./build.sh --host <name>`                                                                 | Target a specific host                                |
| `./build.sh --skip-all`                                                                    | Skip validation (emergency only)                      |

## Introspection

```bash
# Show high-level flake outputs
nix flake show --accept-flake-config --all-systems

# Inspect aggregator keys
nix eval --accept-flake-config --json ".#nixosModules" --apply builtins.attrNames
nix eval --accept-flake-config --json ".#homeManagerModules" --apply builtins.attrNames
nix eval --accept-flake-config --json ".#homeManagerModules.apps" --apply builtins.attrNames

# Evaluate specific host options (substitute the host name)
nix eval ".#nixosConfigurations.<host>.config.boot.loader"
nix eval ".#nixosConfigurations.<host>.config.system.build.toplevel"
```

## External Tooling

| Tool                       | Purpose                 | Example                                     |
| -------------------------- | ----------------------- | ------------------------------------------- |
| Context7 MCP               | Documentation lookups   | Configured via `flake.lib.agents.mcp`       |
| DeepWiki MCP               | GitHub repo exploration | Pass `owner/repo` to the DeepWiki MCP tools |
| `nix-index` / `nix-locate` | Find packaged binaries  | `nix-locate 'bin/act'`                      |
| `gh-actions-run`           | Local GitHub Actions    | `nix develop -c gh-actions-run -n`          |

## Dev Shell Helpers

Available after `nix develop`:

| Command              | Purpose                                              |
| -------------------- | ---------------------------------------------------- |
| `generation-manager` | List, clean, compare and roll back NixOS generations |
| `gh-actions-list`    | List available GitHub Actions jobs                   |
| `gh-actions-run`     | Run GitHub Actions locally via act                   |
| `gh-actions-run -n`  | Dry-run GitHub Actions                               |

## Glossary

| Term                    | Definition                                                                                                                                                                                                      |
| ----------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Aggregator**          | Attribute subtree (e.g., `flake.nixosModules.apps`) that collects modules merged via flake-parts                                                                                                                |
| **Custom module args**  | Per-host arguments injected via `_module.args` (`metaOwner`, `secretsRoot`, `inputs`, `hostName`; `nixosAppHelpers` at flake-parts scope only); see [Custom Module Arguments](02-module-authoring-arguments.md) |
| **Deferred module**     | Value of type `lib.types.deferredModule`, allowing later import into submodule fixpoints                                                                                                                        |
| **Dendritic Pattern**   | Repository pattern coupling import-tree auto-discovery with aggregator-based composition                                                                                                                        |
| **import-tree**         | Function that recursively imports all `.nix` files under a directory                                                                                                                                            |
| **perSystem**           | flake-parts construct yielding system-specific attrsets (packages, dev shells, checks)                                                                                                                          |
| **Two-Context Problem** | Issue where `config.flake.*` and `config.home.*` exist in different evaluation contexts                                                                                                                         |

## Next Steps

- [Pattern Overview](01-pattern-overview.md) -- Dendritic fundamentals
- [Module Authoring](02-module-authoring.md) -- writing modules correctly
- [Troubleshooting](07-troubleshooting.md) -- symptoms and their resolutions
- [`../reference/local-mirrors.md`](../reference/local-mirrors.md) -- mirror paths and host enablement
