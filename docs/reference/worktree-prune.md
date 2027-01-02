# Stale Worktree And Branch Pruning

`scripts/prune-stale-worktrees.sh` detects local branches whose upstream
tracking branch is gone after `git fetch --all --prune`, removes the worktree
backing each branch under the scanned roots, and deletes the local branch. A
Home Manager timer (`modules/git/worktree-prune.nix`, enabled for shared
hosts by `modules/hosts/common/worktree-prune.nix`) runs the safe apply mode
twice a month.
The script also unregisters missing worktrees with a detached HEAD, and can remove [merged ones](#merged-branches).
Issue tracking: `https://github.com/Bad3r/nixos/issues/201`.

## Manual Use

Dry-run report over `$HOME/trees` (default, exits 0):

```sh
scripts/prune-stale-worktrees.sh
```

It downloads new commits from the remotes, but changes no branch, tracking ref or worktree.

Scan the primary checkout too, so branches without a remaining worktree are
included, then apply:

```sh
scripts/prune-stale-worktrees.sh --repo "$HOME/nixos" --apply
```

The rebuilt user environment also installs the same script as `prune-stale-worktrees` on `PATH`.

## Flags

- `--apply`: perform safe deletions. Default is dry-run.
- `--force`: additionally prune candidates whose commits are not known to be on
  the remote, or with a dirty worktree. Implies `--apply`. Never used by the timer.
- `--merged-after-days N`: also prune [merged branches that were never pushed and merged worktrees with a detached HEAD](#merged-branches). Off by default; the timer passes 7.
- `--root DIR` (repeatable): worktree roots to scan. Default `$HOME/trees`.
- `--repo DIR` (repeatable): repositories to scan even without a worktree
  under the roots. Missing paths are reported and skipped.
- `--include GLOB` / `--exclude GLOB` (repeatable): branch-name filters.
- `--backup-retention-days N`: expiry for `refs/prune-backup/*` (default 90,
  `0` disables expiry).
- `--json`: machine-readable summary on stdout instead of text lines.

Exit codes: `0` success, `1` hard error, `2` apply mode was blocked somewhere:
a candidate hit a safety check, a fetch failed, or a `--repo` path was
missing. The systemd unit treats `2` as success because skipped dirty
candidates are expected on a schedule; persistent fetch failures therefore
only surface in the journal, not as a failed unit.

## Safety Model

- Candidates are branches whose configured upstream is `[gone]` after a
  successful `git fetch --all --prune`, missing worktrees with a detached HEAD, and [merged branches and worktrees](#merged-branches).
  A failed fetch skips the whole repository for that run.
- `main`, `master`, the repository default branch, and the branch checked out
  in the primary worktree are never touched.
- A branch that a worktree is rebasing or bisecting is skipped as `reason=in-use`, also with `--force`, because Git refuses to delete it.
  Finish or abort the operation in the reported worktree, or see [Missing worktree](worktree-recovery.md#missing-worktree) when its directory is gone.
- Worktree removal goes through `scripts/git-worktree-remove-safe.sh`, which refuses dirty, untracked, non-disposable-ignored, locked and dirty-submodule state.
  Ignored files that are identical in the primary worktree do not block it.
  It also refuses commits of a detached HEAD that are on no branch, tag or remote, submodule commits or stashes that are on no remote, and uncommitted changes that a rebase or merge set aside.
- The helper is the final arbiter: a worktree the dry-run lists as removable can still be refused at apply time, reported as `reason=helper-refused`.
  Run by hand, the helper takes `--force` to discard that state after listing it.
- A worktree whose directory is gone is only unregistered, without the helper.
  When it has staged changes other than to a `flake.lock` that the branch already has, its submodule repositories hold commits or stashes that are on no remote, or a rebase or merge had set changes aside, the candidate is skipped as `reason=unpushed-submodule`, also with `--force`; see [Missing worktree](worktree-recovery.md#missing-worktree).
- A branch whose worktree was moved with plain `mv` is skipped as `reason=moved`, if it is now at most two levels below a root and in no directory with a leading dot.
  Run `git worktree repair` in the moved directory.
- A missing worktree with a detached HEAD is unregistered too, reported as `branch=(detached)`, or `null` in JSON.
  It is skipped as `reason=unsaved`, also with `--force`, when it has such state or its HEAD is or was on a commit that no branch, tag, remote or pull request has.
- A worktree with a detached HEAD in an unfinished rebase, merge, cherry-pick, revert or bisect is skipped as `reason=in-use`.
- Worktrees with a detached HEAD are left alone when they are locked or outside the roots, and always with `--include`.
  Missing ones are also left alone when they were moved in the same way.
- A deleted branch tip is first preserved as `refs/prune-backup/<branch>/<epoch>`, unless it is reported as `pushed=merged`.
- `pushed=verified` means the remote has the branch tip, or had it when it was last fetched.
  That is the case when the last-seen upstream commit or a remote branch contains it, or when it is the head of a pull request on any remote (`refs/pull/<n>/head`, which GitHub keeps after the branch is deleted).
- An apply run fetches with `--prune`, which deletes the tracking refs of the
  candidates. It first records each branch's upstream commit as
  `refs/prune-upstream/<branch>`, so later runs can still compare.
  The record is deleted together with the branch.
- `pushed=unpushed` means the tip has commits that the last-seen upstream
  commit lacks.
  `pushed=unverified` means another fetch pruned the tracking ref before the
  first apply run recorded it, so there is nothing to compare.
  Both block the candidate without `--force`.
- `--force` stashes dirty worktree state
  (`git stash push --include-untracked`) before removal, so even forced
  cleanup keeps the work recoverable via `git stash list`.
- Orphan directories under the roots (not a worktree, or a broken `gitdir`
  link such as a worktree whose owning repository moved) are reported and
  never deleted.
- Empty container directories left behind under a root are removed with
  `rmdir`, which cannot delete content.

## Merged Branches

With `--merged-after-days N`, a branch is also a candidate when it has no upstream, or tracks the default branch of `origin`, and `N` days passed since the branch and the `HEAD` of its worktree last moved.
`pushed=merged` means the default branch contains its tip.
`pushed=equivalent` means the default branch has every patch in other commits; a branch with merge commits of its own never qualifies.
Other branches without an upstream stay and count as `no-upstream`.

A worktree with a detached HEAD is removed under the same limit when the default branch contains its `HEAD`.
It is skipped as `reason=dirty` with local changes other than [`flake.lock` drift](#flakelock-exception) and as `reason=unsaved` when its `HEAD` was on a commit that no branch, tag, remote or pull request has, both also with `--force`.

## flake.lock Exception

A stale worktree whose only dirty path is `flake.lock` counts as disposable
lockfile drift: the drift is discarded with
`git restore --source=HEAD --staged --worktree -- flake.lock` and cleanup
continues on the safe path, reported as `flake-lock-drift=discarded`. If any
other path is dirty, including an untracked `flake.lock`, the candidate is
skipped without `--force`.

## Scheduled Cleanup

`programs.worktreePrune` (Home Manager) provisions a user service and timer:

- `OnCalendar=*-*-01,15 05:00:00` by default. systemd has no `biweekly`
  shorthand; the 1st and 15th give an approximately two-week cadence.
- `Persistent=true`, so a missed run fires after the next login or boot.
- The service runs `prune-stale-worktrees --apply` with the configured roots
  and repos, never `--force`, without password prompts and with a 30 minute
  timeout.
- Shared hosts enable it for the primary user with the `~/nixos` checkout as
  an explicit `--repo`. Disable per host or per user by setting
  `programs.worktreePrune.enable = false;` at a higher priority, or adjust
  `roots`, `repos`, `schedule`, `mergedAfterDays`, and `backupRetentionDays`.

Inspect scheduled runs:

```sh
systemctl --user list-timers worktree-prune.timer
journalctl --user -u worktree-prune.service
```

## Recovery

[Recover what a worktree cleanup removed or kept](worktree-recovery.md).

## Tests

```sh
tests/prune-stale-worktrees/run.sh
```

The suite covers dry-run reporting, safe apply, protected refs, the unpushed
guard, dirty and `flake.lock`-only handling, `--force` stash behavior,
branch-only deletion, multi-root scans, orphan reporting, backup expiry,
fetch failure, filters, and JSON output validity.
