# Fork Sync Automation

Each flake-input fork carries a scheduled GitHub workflow, `sync-upstream.yml`
in its workflow folder, that merges the same-named upstream branch into the fork branch every 8 hours. `git-fork-sync` from
`modules/apps/git-fork-utils.nix` remains the one-command manual sync and the
conflict-recovery path.

## Covered Forks

| Fork                   | Branch             | Upstream                     | Local clone                               |
| ---------------------- | ------------------ | ---------------------------- | ----------------------------------------- |
| `Bad3r/nixpkgs`        | `nixpkgs-unstable` | `NixOS/nixpkgs`              | `/data/projects/igit/fork-nixpkgs`        |
| `Bad3r/home-manager`   | `master`           | `nix-community/home-manager` | `/data/projects/igit/fork-home-manager`   |
| `Bad3r/stylix`         | `master`           | `nix-community/stylix`       | `/data/projects/igit/fork-stylix`         |
| `Bad3r/llm-agents.nix` | `main`             | `numtide/llm-agents.nix`     | `/data/projects/igit/llm-agents.nix-fork` |

## Behavior

- Schedule: `17 */8 * * *` (every 8 hours), plus `workflow_dispatch` for
  manual runs.
- The job calls `POST /repos/{owner}/{repo}/merge-upstream`, the API behind
  the GitHub "Sync fork" button. No checkout happens, so scheduled runs stay
  cheap even for nixpkgs.
- Outcomes: `none` when the fork is not behind upstream (no empty commits),
  `fast-forward` when the fork carries no local commits, `merge` when the
  histories diverged and merge cleanly.
- A merge conflict fails the API call with HTTP 409, the run fails, and
  GitHub sends the standard workflow-failure notification. The workflow never
  force-pushes and never rewrites fork history.
- The run step summary records the merge type, the upstream message, and the
  branch head SHA before and after the sync.

## Requirements

- The workflow file must live on the fork default branch; scheduled workflows
  fire only from the default branch. Every covered fork uses its flake branch
  as the default branch.
- GitHub Actions must be enabled on the fork repository.
- GitHub disables scheduled workflows in public repositories after 60 days
  without repository activity. If GitHub sends such a notice, re-enable with
  `gh workflow enable sync-upstream.yml -R <owner>/<repo>`.

## Fork Hygiene

`sync-upstream` is the only active workflow on each covered fork. Workflow
files inherited from upstream stay in the tree but are disabled server side,
and Dependabot security updates are off:

- Upstream deploy workflows fail on a fork. The home-manager `GitHub Pages`
  workflow gets a 403 pushing `gh-pages` as `github-actions[bot]`, and the
  stylix `Documentation` workflow gets a 404 from `actions/deploy-pages`
  because the fork has no Pages environment.
- Guarded upstream workflows (nixpkgs `Bot`, `Periodic Merges`, `Teams`)
  skip on forks but keep logging scheduled runs.
- Dependabot security updates attempt update jobs against manifests the fork
  never edits and fail; upstream fixes arrive through the sync instead.
  Vulnerability alerts stay enabled. The `Dependabot Updates` and
  `Dependency Graph` entries in the Actions tab are dynamic system workflows
  and cannot be disabled by workflow id.

The installer applies this hygiene. Pushes made by the sync workflow itself
use `GITHUB_TOKEN` and trigger no other workflows; the hygiene matters for
manual pushes such as cherry-picks. Re-enable a specific workflow with
`gh workflow enable <id> -R <owner>/<repo>` (find ids with
`gh workflow list --all -R <owner>/<repo>`).

## Manual Operations

Dispatch and watch a sync run:

```sh
gh workflow run sync-upstream.yml -R Bad3r/nixpkgs --ref nixpkgs-unstable
gh run list --workflow=sync-upstream.yml -R Bad3r/nixpkgs --limit 1
```

Sync a local clone, which is also the conflict-recovery path (resolve the
merge locally, then push):

```sh
git-fork-sync -c /data/projects/igit/fork-nixpkgs
```

## Adding A Fork

Run the installer against a local clone checked out on the fork default
branch:

```sh
scripts/install-fork-sync-workflow.sh /data/projects/igit/<clone>
```

The installer enables GitHub Actions when disabled, disables inherited
upstream workflows, and commits and pushes the canonical workflow. Then it
disables inherited workflows that GitHub lists only after the push, disables
Dependabot security updates, and dispatches a verification run. The
canonical workflow content lives in the installer heredoc; keep changes to
the workflow and the installer in one commit.
