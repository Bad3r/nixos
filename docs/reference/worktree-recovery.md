# Worktree cleanup recovery

[prune-stale-worktrees](worktree-prune.md) backs up a branch before it deletes it, except one reported as `pushed=merged`, whose commits are in the default branch.
It stashes changes that `--force` removes, and keeps a missing worktree that still holds unsaved work.

## Deleted branch

List the backups, then recreate the branch from one:

```sh
git for-each-ref refs/prune-backup
git branch <name> "$(git rev-parse 'refs/prune-backup/<name>/<epoch>')"
```

Later apply runs delete backups older than `--backup-retention-days`.

## Forced removal

`git stash list` shows the changes as `prune-stale-worktrees: <branch> <timestamp>`.
Restore them with `git stash apply`.
Discarded `flake.lock` drift is not preserved.

## Missing worktree

`<git-common-dir>/worktrees/<name>` still holds the state of a worktree whose directory is gone.
Unregistering the worktree deletes it, so save what you need before you run `git worktree remove <path>`.
Unless `gc.worktreePruneExpire` is `never` for the repository, don't wait long: Git's own maintenance unregisters a missing worktree after that time, three months by default.

- `logs/HEAD` names the commits of an unfinished rebase or a detached HEAD.
  Keep one with `git branch <name> <commit>`.
- Keep the changes that a rebase or merge set aside with `git stash store <commit>`; the report names the commit.

### Staged changes

Print a tree that holds the staged files, then write one of them in another worktree:

```sh
GIT_DIR=<git-common-dir>/worktrees/<name> GIT_WORK_TREE=. git write-tree
git restore --source=<tree> -- <file>
```

`git write-tree` refuses an index with unresolved conflicts.
List its files instead, then print one:

```sh
GIT_DIR=<git-common-dir>/worktrees/<name> GIT_WORK_TREE=. git ls-files --stage
git cat-file blob <id>
```

### Submodules

What is reported `in <submodule>` exists only in `<git-common-dir>/worktrees/<name>/modules/<submodule>`.
The report lists commits and stashes that are on no remote, including commits amended before their push.
For an unreadable history, inspect that repository yourself.

Push the commit to another clone of the submodule, with `stash@{<n>}` as the commit for a stash:

```sh
export GIT_DIR=<git-common-dir>/worktrees/<name>/modules/<submodule> GIT_WORK_TREE=.
git push <clone> <commit>:refs/heads/<new-branch>
unset GIT_DIR GIT_WORK_TREE
```

Staged changes have no commit, so make one before the push, with both variables still set:

```sh
git commit-tree "$(git write-tree)" -p HEAD -m staged
```

In that clone, restore a stash or set-aside changes with `git stash apply <new-branch>`.
