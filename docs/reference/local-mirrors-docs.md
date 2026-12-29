# Local mirror docs

Two services publish documentation trees from mirrors after each successful [sync](local-mirrors-sync.md), each switched on under its own `programs.gitMirror` option.
A tree lands beside its source mirror in a directory with a `-docs` suffix, and `current` in it is a symlink to the newest published revision.
Each service holds the same lock as the sync job of its mirror, so neither service reads a checkout mid-sync.
Each keeps the newest `maxRevisions` revisions by modification time and exits early when `current` already matches the source.
The Python publisher always keeps the revision it just published, which counts toward `maxRevisions`.

Run a service and read its log, as the owner:

```sh
systemctl --user start git-mirror-firefox-docs.service
journalctl --user -u git-mirror-firefox-docs.service -n 100 --no-pager
```

The Python publisher runs and logs the same way under `git-mirror-python-docs.service`.

## Firefox source docs

`git-mirror-firefox-docs.service` runs `./mach doc` in the Firefox mirror, configured under `programs.gitMirror.firefoxDocs`.
The output stays outside the checkout.

| Path in `mozilla-firefox-firefox-docs` | Content                       |
| -------------------------------------- | ----------------------------- |
| `current`                              | Newest build                  |
| `revisions/<sha>/<format>`             | Build of one source revision  |
| `last-built-revision`                  | Revision and options of build |
| `state`, `cache`                       | `mach` state and caches       |

A change to the `mach doc` options rebuilds the current revision, since `last-built-revision` records them.
The service skips a mirror without a checkout, an executable `mach`, or a valid `HEAD`.
It fails on a checkout with tracked edits; untracked local files do not block a build.
A build that changes tracked files logs a warning; the next sync stashes those edits.
With `linkcheck` set, a second `mach doc --linkcheck` pass writes to `linkcheck/<sha>`, pruned like the builds.

## Python documentation sources

`git-mirror-python-docs.service` publishes the `Doc/` tree of the current stable CPython branch, configured under `programs.gitMirror.pythonDocs`.
CPython `main` tracks the next release, so the service reads the stable minor version from the first `Python 3.<minor> documentation` phrase on the `versionUrl` page.
It archives `Doc/` from `origin/<major.minor>`, fetching that branch when the mirror lacks it.
When the Python project promotes a new stable version, the next run moves `current` to its branch.

| Path in `python-cpython-docs`  | Content                         |
| ------------------------------ | ------------------------------- |
| `current`                      | Newest `Doc/` tree              |
| `revisions/<branch>-<sha>/Doc` | Tree of one branch and commit   |
| `current-branch`               | Branch, commit, and version URL |

A tree missing any of `conf.py`, `contents.rst`, or `library/` is never published.
An incomplete revision directory is deleted and extracted again.

## Failures

### Published docs stop updating

The docs services start only after a successful sync, so one failing spec freezes `current` in both trees.
Fix the sync, or start a docs service by hand to publish from its mirror as it stands.

### `refusing to build from a dirty Firefox checkout`

The Firefox mirror has tracked edits; untracked local files do not trigger this.
The next sync stashes those edits.
Start a sync, which starts the docs service when it succeeds.

### `failed to resolve current stable Python branch`

The `versionUrl` page loaded, but no line on it holds the `Python 3.<minor> documentation` phrase the publisher parses.
An unreachable page fails the service with curl's own error instead, and a later run tries again.

```sh
curl -fsSL https://docs.python.org/3/ | grep -oE 'Python 3\.[0-9]+(\.[0-9]+)? [Dd]ocumentation'
```

A changed page needs the pattern in `modules/git/_python-docs-publisher.nix` updated.
