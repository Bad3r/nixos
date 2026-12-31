# Repository Instructions

A personal NixOS configuration built with the Dendritic Pattern: every `.nix`
file under `modules/` is a flake-parts module that is imported automatically.
Files move freely and nothing imports a module by literal path. A `_` prefix
opts a file out, which is how private helpers and experiments stay unloaded.
Architecture docs live under `docs/architecture/`.

Nothing outside this repository consumes it. Backward compatibility is never
a goal: remove legacy support instead of carrying both paths.

## Modules

- Modules register under `flake.nixosModules` and `flake.homeManagerModules`,
  and hosts compose them from those namespaces. Use `lib.hasAttrByPath` with
  `lib.getAttrFromPath` for optional modules to avoid ordering issues.
- Cross-host logic lives in `modules/hosts/common/` and feeds the
  `hosts-common` aggregate. Per-host overrides win because
  `modules/configurations/nixos.nix` imports the aggregate ahead of each
  registered host's own module (registry:
  `modules/hosts/common/registry.nix`). Host iteration belongs to
  `modules/configurations/nixos.nix` alone: iterating `flake.lib.nixos.hosts`
  from a common module can recurse infinitely.
- Device policy shared by several apps belongs in the common aggregate; app
  modules own their packages and wrappers.
- `modules/hosts/common/apps-enable.nix` sets app defaults at
  `lib.mkOverride 1100` and per-host files override at 1000.
- A program outside the NixOS base reaches PATH only through its own app
  module, built from that module's `package` option. A module that needs
  another app turns the app's row on with `lib.mkOverride 1050 true` rather
  than installing it, and `host-<host>-apps-match-registry` fails when a row
  evaluates to anything else or another module installs the package of an app
  whose row is off.
- Everything runs CppNix from the nixpkgs pin (`modules/base/nix-package.nix`).
  `flake.nix#nixConfig` carries only what Nix needs before the module graph
  loads, `modules/base/nix-settings.nix` owns the rest, and cache topology sits
  in `.github/actions/install-nix/substituters.conf` and
  `modules/meta/cache-roots.nix`. Adding a cache is a policy decision for the
  user.
- The nixpkgs, home-manager, stylix, and llm-agents.nix inputs track Bad3r's
  forks (`docs/reference/fork-sync-automation.md`). A package or module fix
  lands on the fork branch, not in a local override or consumer-side
  workaround: validate it with `--override-input`, push the fork branch, then
  update the lock.
- Unfree packages are allowlisted with `nixpkgs.allowedUnfreePackages` next to
  the module that installs them.
- Local mirrors are listed in `modules/hosts/common/mirrors.nix`;
  `docs/reference/local-mirrors.md` covers adding one.
- Secrets use sops-nix: encrypt with `sops secrets/<name>.yaml`, declare under
  `sops.secrets."<namespace>/<name>"`, and consume the entry's `.path`.
- Code in another language that is longer than 15 lines goes in its own file
  next to the module, so that formatters and linters see it. Shell is read
  with `builtins.readFile` after a few lines that assign its Nix values, as in
  `modules/agents/hooks/scratch-guard.nix`. A standalone Python script runs by
  path and takes them as arguments, as in `modules/agents/hooks/backup-guard.nix`.
  Package build steps, fragments that Nix generates and VM test scripts stay
  inline.
- Identifiers are lowercase and hyphenated.

## Workflow

- Work in a linked worktree on a `<type>/<name>` branch
  (`git worktree add "$HOME/trees/nixos/<type>-<name>" -b "<type>/<name>"`,
  with Conventional Commits types) and open a PR whose body has `## Summary`
  and `## Test plan`. Commits land on `main` directly only when the user says
  so in the session for that commit or push.
- Flake commands take the bare `.` ref in every checkout, linked worktrees
  included. The `git+file` fetcher reads tracked files only: stage a new file,
  or mark it with `git add -N`, before a flake command evaluates it.
  A flake command on a dirty tree needs `secrets/` initialized, which the
  `post-checkout` hook normally does. Otherwise Nix fails with
  `Failed to fetch git repository '…/secrets'`; run
  `git submodule update --init secrets` to recover.
- Hooks run through
  `nix develop -c prek run --all-files --hook-stage manual`.
  Hand-written Markdown follows `docs/technical-writing/style-guide.md`,
  enforced by the `docs-style` hook.
- Remove a finished worktree with `scripts/git-worktree-remove-safe.sh <path>`,
  because the `secrets/` submodule makes plain `git worktree remove` refuse.
- `docs/` and `scripts/` each carry their own `AGENTS.md`; read that file
  before editing in either directory.

## Validation

- Value edits: `nix run .#treefmt -- .` plus a targeted `nix eval`.
- Structural changes (new modules, options, imports, argument shapes):
  `nix flake check --accept-flake-config --no-build --offline`.
- Host closures:
  `nix build ".#nixosConfigurations.$HOSTNAME.config.system.build.toplevel"`.
- Overlay or override changes that can affect cache coverage:
  `scripts/cache-coverage.sh --host $HOSTNAME`
  (`docs/reference/cache-coverage.md`).
- Workflows: `nix develop -c gh-actions-list`, then `gh-actions-run`
  (`-n` for a dry run) through `act`; static checks come first, and the full
  run is for workflow-path changes or an explicit request.
- Credential sweep over the full history: `nix run .#hook-gitleaks` on a
  complete clone.
