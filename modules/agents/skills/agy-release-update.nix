_:
let
  skillBody = ''
    ## When To Use

    Use when a new Antigravity CLI (`agy`) release ships and both
    `/data/projects/igit/gravityFalls` and downstream `~/nixos` must update to
    target it.

    Non-goals:

    - Unrelated `~/nixos` flake input bumps that do not touch `agy` patches or
      templates.
    - Backporting patches for older `agy` versions (`GravityFalls` targets only
      the latest pinned release).

    ## Step 1: Start From Updated `main` in GravityFalls

    Verify the active branch before creating a branch; `/data/projects/igit/gravityFalls`
    is often left checked out on the previous `feat/agy-*` branch.

    ```bash
    git -C /data/projects/igit/gravityFalls status --short --branch
    git -C /data/projects/igit/gravityFalls fetch origin main
    git -C /data/projects/igit/gravityFalls switch main
    git -C /data/projects/igit/gravityFalls pull --ff-only origin main
    git -C /data/projects/igit/gravityFalls switch -c feat/agy-<version>
    ```

    If the working tree has unrelated edits or an active branch must stay checked
    out, create a linked worktree from `origin/main` instead of branching from
    current `HEAD`.

    ## Step 2: Pin the New `agy` Release and Inspect Drift

    Read `/data/projects/igit/gravityFalls/AGENTS.md` and its `docs/` files
    before editing patch logic.

    ```bash
    cd /data/projects/igit/gravityFalls
    scripts/update-agy-input.py --version <version>
    cargo run -p gfs_cli -- agy diff <old-bin> <new-bin>
    cargo run -p gfs_cli -- agy inspect <new-bin> --section all
    ```

    Extract modular templates into a temporary directory under `$TMPDIR` and diff
    against `templates/` to inspect prompt, fragment, and asset changes:

    ```bash
    cargo run -p gfs_cli -- agy extract-templates <new-bin> "$TMPDIR/templates-new" --modular
    diff -ru templates "$TMPDIR/templates-new"
    ```

    ## Step 3: Adapt, Deprecate, and Add Configurable Patches

    1. Fix or adapt existing patch sets, templates, and synthetic tests in
       `crates/gfs/tests/go_synthetic/` for `<version>`.
    2. Delete obsolete patches, templates, and code paths that `<version>` no
       longer needs; record each deprecation and its reason for the PR body.
    3. Review upstream changes between `<old>` and `<new>` for new configurable
       patches that give the user useful control.
    4. Keep every new parameterized patch aligned with upstream `agy` behavior by
       default (`PatchConfig::default()`), expose it across library, CLI, and
       `flake.nix` (`lib.patchAgy`), and add both synthetic and oracle tests.
    5. Update `AGENTS.md`, `README.md`, and `docs/` to match the new version and
       patch inventory.

    ## Step 4: Validate and Open the GravityFalls PR

    ```bash
    cd /data/projects/igit/gravityFalls
    cargo nextest run --workspace
    cargo clippy --workspace --all-targets
    nix flake check
    ```

    Run repository formatting and pre-commit hooks, push `feat/agy-<version>`,
    and open a GitHub PR in `Bad3r/GravityFalls`.

    The GravityFalls PR body must include:

    - What changed upstream in `agy` between `<old>` and `<version>`.
    - What changed in `GravityFalls` (adapted patches, deprecated/removed patches
      with reasons, new configurable patches, and template changes).
    - Validation commands and observed results.

    ## Step 5: Update Downstream `~/nixos` in a Linked Worktree and Open Its PR

    Follow `~/nixos/AGENTS.md` (linked worktree on a `<type>/<name>` branch off
    updated `main`):

    ```bash
    git -C ~/nixos fetch origin main
    git -C ~/nixos worktree add "$HOME/trees/nixos/feat-agy-<version>" -b "feat/agy-<version>" origin/main
    ```

    1. Update `flake.lock` inputs (`gravityfalls`, and `llm-agents` when needed)
       to reference the pushed `GravityFalls` branch or commit.
    2. Adapt `modules/agents/antigravity-cli/` (`_binary-patches.nix`,
       `nixos.nix`, `checks.nix`, templates, options, assertions, and docs) for
       any deprecated, renamed, or newly added patches.
    3. Stage any new files (`git add -N`) before evaluating the flake, then
       validate from the worktree root:

    ```bash
    nix run .#treefmt -- .
    nix flake check --accept-flake-config --no-build --offline
    nix build ".#nixosConfigurations.''${HOSTNAME%%.*}.config.system.build.toplevel"
    ```

    4. Push `feat/agy-<version>` and open a GitHub PR in `~/nixos` with
       `## Summary` and `## Test plan`, noting the cross-PR dependency on the
       `GravityFalls` PR if it is still open.

    ## Deliverables Checklist

    - Clean `feat/agy-<version>` branch based on `origin/main` in both repos.
    - Both PRs opened and reported with their URLs (`GravityFalls` and `~/nixos`).
    - Validation outputs recorded for both repos.
  '';
in
{
  flake.lib.agents._internal.skills.raw.agy-release-update = {
    name = "agy-release-update";
    title = "Antigravity Release Update (GravityFalls and NixOS)";
    description = "Update GravityFalls to a new agy release (oracle pins, patch adaptation, deprecation, new configurable patches, PR) and sync downstream ~/nixos in a paired PR.";
    app = "antigravity-cli";
    body = skillBody;

    antigravity = { };

    codex = {
      openaiYaml.interface = {
        display_name = "Agy Release Update";
        short_description = "Update GravityFalls and downstream ~/nixos for a new agy release";
        default_prompt = "Update GravityFalls to the new agy release on a clean branch from main, open its PR, then update downstream ~/nixos in a linked worktree PR.";
      };
    };

    claude = {
      frontmatter = {
        "argument-hint" = "[target agy version]";
      };
    };
  };
}
