_:
let
  gravityFalls = "$HOME/trees/gravityFalls/feat-agy-<version>";
  nixos = "$HOME/trees/nixos/feat-agy-<version>";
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

    Replace `<version>` with the target release throughout. Substitute absolute
    paths for `<old-bin>` and `<new-bin>`. Run each block in a fresh shell.
    Stop on any setup failure.

    Use a linked worktree to preserve the original branch and local edits.

    ```bash
    repo=/data/projects/igit/gravityFalls
    git -C "$repo" status --short --branch &&
      git -C "$repo" fetch origin main &&
      git -C "$repo" worktree add -b "feat/agy-<version>" "${gravityFalls}" FETCH_HEAD
    ```

    Run all GravityFalls edits, checks, commits, and PR commands in
    `${gravityFalls}`. Read its `AGENTS.md` and `docs/` before editing.

    ## Step 2: Pin the New `agy` Release and Inspect Drift

    ```bash
    cd "${gravityFalls}" || exit 1
    scripts/update-agy-input.py --version "<version>"
    cargo run -p gfs_cli -- agy diff "<old-bin>" "<new-bin>"
    cargo run -p gfs_cli -- agy inspect "<new-bin>" --section all
    ```

    Extract modular templates into a temporary directory under `$TMPDIR` and diff
    against `templates/` to inspect prompt, fragment, and asset changes:

    ```bash
    cd "${gravityFalls}" || exit 1
    cargo run -p gfs_cli -- agy extract-templates "<new-bin>" "$TMPDIR/templates-new" --modular
    diff -ru templates "$TMPDIR/templates-new"
    ```

    ## Step 3: Adapt, Deprecate, and Add Configurable Patches

    1. Fix or adapt existing patch sets, templates, and synthetic tests in
       `crates/gfs/tests/go_synthetic/` for `<version>`.
    2. Delete obsolete patches, templates, and code paths that `<version>` no
       longer needs; record each deprecation and its reason for the PR body.
    3. Review upstream changes between `<old>` and `<version>` for new configurable
       patches that give the user useful control.
    4. Keep every new parameterized patch aligned with upstream `agy` behavior by
       default (`PatchConfig::default()`), expose it across library, CLI, and
       `flake.nix` (`lib.patchAgy`), and add both synthetic and oracle tests.
    5. Update `AGENTS.md`, `README.md`, and `docs/` to match the new version and
       patch inventory.

    ## Step 4: Validate and Open the GravityFalls PR

    ```bash
    cd "${gravityFalls}" || exit 1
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
    git -C ~/nixos status --short --branch &&
      git -C ~/nixos fetch origin main &&
      git -C ~/nixos worktree add -b "feat/agy-<version>" "${nixos}" FETCH_HEAD
    ```

    Run all remaining steps in `${nixos}`.

    1. If the GravityFalls PR is open, temporarily set the `gravityfalls` URL
       in `flake.nix` to `github:Bad3r/GravityFalls/<sha>`. Use the full pushed
       PR head SHA. Run `nix flake update gravityfalls` and verify the locked
       revision matches that SHA. Include both files in the downstream commit.
       If already merged, update the unchanged default input directly.
       Update `llm-agents` separately only if the release requires it.
    2. Adapt `modules/agents/antigravity-cli/` (`_binary-patches.nix`,
       `nixos.nix`, `checks.nix`, templates, options, assertions, and docs) for
       any deprecated, renamed, or newly added patches.
    3. Stage any new files (`git add -N`) before evaluating the flake, then
       validate from the worktree root:

    ```bash
    cd "${nixos}" || exit 1
    nix run .#treefmt -- .
    nix flake check --accept-flake-config --no-build --offline
    nix build ".#nixosConfigurations.''${HOSTNAME%%.*}.config.system.build.toplevel"
    ```

    4. Push `feat/agy-<version>` and open a GitHub PR in `~/nixos` with
       `## Summary` and `## Test plan`, noting the cross-PR dependency on the
       `GravityFalls` PR if it is still open.

    5. Before merging downstream, wait for the GravityFalls PR to merge.
       Remove any temporary SHA from the URL to restore
       `github:Bad3r/GravityFalls`. Run `nix flake update gravityfalls` again.
       Verify the locked revision includes the merged changes on `main`.
       Repeat the downstream checks and push the final changes.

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
