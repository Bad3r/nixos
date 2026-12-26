# Local mirror troubleshooting

The sync logs each spec's progress and failures to the user journal, and each docs service logs under its own unit:

```sh
journalctl --user -u git-mirror.service -n 100 --no-pager
```

## `mirror root <root> is absent`

The volume that holds the root is not mounted, and `local-mirrors-root.service` provisions the root only on that volume.

```sh
systemctl status local-mirrors-root.service
```

Mount the volume, then provision the root and sync:

```sh
sudo systemctl restart local-mirrors-root.service
systemctl --user start git-mirror.service
```

## `mirror root <root> was not provisioned by local-mirrors-root.service`

The root lacks the stamp that `local-mirrors-root.service` writes, so it sits on the wrong filesystem or was created by hand.

```sh
systemctl status local-mirrors-root.service
```

Mount the volume if it is missing, then provision the root in place and sync:

```sh
sudo systemctl restart local-mirrors-root.service
systemctl --user start git-mirror.service
```

## `<spec>: maintenance lock <lock> is held by a running process`

Another `git maintenance run` holds `objects/maintenance.lock` in that mirror.

```sh
fuser -v <lock>
```

Let that process finish or stop it, then start a sync.

## `<spec>: maintenance failed`

A maintenance task failed, and git's own error sits just above this line in the journal.
A full or read-only filesystem and a corrupt object store both fail this way.

```sh
git -C "$LOCAL_MIRRORS/<dir>" fsck --connectivity-only
```

Free space or fix permissions; for a corrupt mirror, move its directory out of the root and start a sync, which clones it again.

## `<spec>: clone failed` or `fetch failed` after the retries

The upstream is unreachable, has moved, or asks for credentials, which the sync never answers.

```sh
git ls-remote <url>
```

A network outage clears on a later run.
A moved, deleted, or private repository needs its spec replaced or removed in `modules/hosts/common/mirrors.nix`.

## `<spec>: checkout failed` after the retries, or `flush failed`

The clone was downloaded, but its files could not be written.
A smudge filter such as Git LFS, a full filesystem, and an I/O error all fail this way, and git's own error sits just above this line.
Later syncs repeat only the checkout, or the whole clone when the flush right after the download failed.
`flush failed` in an existing mirror stops the sync before the update; the next sync tries again.

## `<spec>: not a git repo`

The mirror path holds a directory without `.git`.
Move it out of the root and start a sync, which clones the spec into the freed path.

## `<spec>: update failed`

Git stopped before it had written every file, so `HEAD` stays at the old commit.
The usual causes are a full filesystem, a failing smudge filter, and a leftover `.git/index.lock`.
Git's own error sits just above this line, and the next sync undoes the unfinished update first.

## `<spec>: cannot undo an unfinished update`

An earlier update failed or was interrupted, and git could not bring back the files from before it.
After a power loss or `SIGKILL`, the cause is usually a leftover `.git/index.lock`, which a sync removes once it is an hour old.
Git's own error sits just above this line.

## `<spec>: cannot finish an unfinished update`

An earlier update wrote every file but could not move `HEAD`, and it still can't.
The cause is usually a leftover `.git/HEAD.lock` or `.git/refs/heads/<branch>.lock`, which a sync removes once it is an hour old.

## `<spec>: stash failed`

Git could not stash the mirror's local changes, so the sync stopped before the reset.
A leftover `.git/index.lock` causes this too, and a sync removes it once it is an hour old.
Unmerged paths from a conflicted merge, rebase, or cherry-pick block the stash, and git's own error sits just above this line.

```sh
git -C "$LOCAL_MIRRORS/<dir>" status
```

Finish or abort that operation, or move the work into a separate clone, then start a sync.

## `<spec>: local file check failed; refusing update`

An untracked or ignored local file or directory conflicts with a path in upstream or in `HEAD`, such as a local directory where a tracked file was.
A non-empty submodule directory also blocks an upstream revision that drops or replaces that submodule.
The preceding `refusing to overwrite local path` line names the collision.
The sync stops before stashing, so the checkout, index, and tracked edits stay as they were.
After an interrupted update, the sync has already brought back the old files and may have staged the ones you edited since.

Move the conflicting local path outside the mirror, then start a sync.
Local files at unrelated paths need no action.

## `<spec>: backup branch failed`

Git could not write the backup branch, so the sync stopped before the reset with the diverged commits still on `HEAD`.
Git's error above this line names the cause, such as a full filesystem or an unwritable `.git/refs` directory.
Uncommitted changes from that run already sit in the newest `git-mirror:` stash:

```sh
git -C "$LOCAL_MIRRORS/<dir>" stash list
```

Free space or fix the permissions, then start a sync.

## `git-mirror.service` fails with `start-limit-hit`

Repeated failures used up the unit's start limit, so neither a restart nor the timer starts it until the limit interval passes.

```sh
systemctl --user status git-mirror.service
```

Fix the failing spec from its log line, then clear the limit and sync:

```sh
systemctl --user reset-failed git-mirror.service
systemctl --user start git-mirror.service
```

## Published docs stop updating

The docs services start only after a successful sync, so one failing spec freezes `current` in both trees.
Fix the sync, or start a docs service by hand to publish from its mirror as it stands.

## `refusing to build from a dirty Firefox checkout`

The Firefox mirror has tracked edits; untracked local files do not trigger this.
The next sync stashes those edits.
Start a sync, which starts the docs service when it succeeds.

## `failed to resolve current stable Python branch`

The `versionUrl` page loaded, but no line on it holds the `Python 3.<minor> documentation` phrase the publisher parses.
An unreachable page fails the service with curl's own error instead, and a later run tries again.

```sh
curl -fsSL https://docs.python.org/3/ | grep -oE 'Python 3\.[0-9]+(\.[0-9]+)? [Dd]ocumentation'
```

A changed page needs the pattern in `modules/git/_python-docs-publisher.nix` updated.
