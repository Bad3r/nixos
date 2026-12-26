#!/usr/bin/env bash
set -euo pipefail

# Runs the installer against a local bare repository that stands in for GitHub.
subject="$(cd "$(dirname "$0")/../.." && pwd)/scripts/install-fork-sync-workflow.sh"
test_root="$(mktemp -d)"
trap 'rm -rf "$test_root"' EXIT
export HOME="$test_root/home" GIT_CONFIG_GLOBAL="$test_root/gitconfig" GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME" "$test_root/bin" "$test_root/remote/me"
workflow=.github/workflows/sync-upstream.yml

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	cat "$test_root/output" >&2 || true
	exit 1
}

bash_path="$(command -v bash)"
{
	printf '#!%s\n' "$bash_path"
	cat <<'GH'
printf '%s\n' "$*" >>"$GH_CALLS"
case "$*" in
*.parent.full_name*) echo up/fork ;;
*default_branch*) echo main ;;
*.enabled*) echo "${ACTIONS_ENABLED:-true}" ;;
esac
GH
} >"$test_root/bin/gh"
# Git passes the remote command as the last argument.
# shellcheck disable=SC2016 # The stub expands it.
{
	printf '#!%s\n' "$bash_path"
	printf 'cd %q && git shell -c "${@: -1}"\n' "$test_root/remote"
} >"$test_root/bin/ssh"
chmod +x "$test_root/bin/gh" "$test_root/bin/ssh"
export PATH="$test_root/bin:$PATH" GIT_SSH="$test_root/bin/ssh" GH_CALLS="$test_root/gh-calls"

git config --global user.name fixture
git config --global user.email fixture@example.invalid
git config --global init.defaultBranch main
remote="$test_root/remote/me/fork.git"
clone="$test_root/clone"
git init -q --bare "$remote"
git clone -q git@github.com:me/fork.git "$clone" 2>/dev/null
git -C "$clone" commit -q --allow-empty -m initial
git -C "$clone" push -q origin main main:topic

single="$test_root/single"
git clone -q --single-branch -b topic git@github.com:me/fork.git "$single"
git -C "$single" switch -qc main
printf 'unfinished\n' >"$single/draft"
git -C "$single" add draft
git -C "$single" commit -qm draft
: >"$GH_CALLS"
if ACTIONS_ENABLED=false "$bash_path" "$subject" "$single" >"$test_root/output" 2>&1; then
	fail 'a push from a clone of another branch succeeded'
fi
if git -C "$remote" cat-file -e main:draft 2>/dev/null; then fail 'a clone of another branch pushed an unrelated commit'; fi
[[ ! -e "$single/$workflow" ]] || fail 'a refused run wrote the workflow'
[[ $(<"$GH_CALLS") != *'--method'* ]] || fail 'a refused run changed the settings of the fork'
printf 'ok: a refused run changes nothing\n'

printf 'unfinished\n' >"$clone/draft"
git -C "$clone" add draft
printf '#!%s\nexit 1\n' "$bash_path" >"$remote/hooks/pre-receive"
chmod +x "$remote/hooks/pre-receive"
if "$bash_path" "$subject" "$clone" >"$test_root/output" 2>&1; then fail 'a refused push succeeded'; fi
[[ $(git -C "$clone" show --format= --name-only HEAD) == "$workflow" ]] || fail 'the commit holds more than the workflow'
[[ $(git -C "$clone" log -1 --format=%B) == *'[skip ci]'* ]] || fail 'the push can start inherited workflows'
[[ $(git -C "$clone" diff --cached --name-only) == draft ]] || fail 'the staged file is no longer staged'
printf 'ok: the commit leaves out other staged files\n'

rm "$remote/hooks/pre-receive"
git -C "$clone" commit -qm draft
head=$(git -C "$clone" rev-parse HEAD)
if "$bash_path" "$subject" "$clone" >"$test_root/output" 2>&1; then fail 'a push with an unrelated commit succeeded'; fi
[[ $(<"$test_root/output") =~ $'\n  '[0-9a-f]+' draft'$'\n' ]] || fail 'the unrelated commit was not named'
[[ $(git -C "$clone" rev-parse HEAD) == "$head" ]] || fail 'a refused run left a commit behind'
if git -C "$remote" cat-file -e main:draft 2>/dev/null; then fail 'an unrelated commit was pushed with the workflow'; fi
printf 'ok: a run that would publish an unrelated commit stops\n'

git -C "$clone" reset -q --soft HEAD~
"$bash_path" "$subject" "$clone" >"$test_root/output" 2>&1 || fail 'the second run failed'
git -C "$remote" cat-file -e "main:$workflow" || fail 'the second run did not push the workflow'
printf 'ok: a second run pushes what the first one could not\n'

chmod +x "$clone/$workflow"
git -C "$clone" commit -qam draft
"$bash_path" "$subject" "$clone" >"$test_root/output" 2>&1 || fail 'the third run failed'
if git -C "$remote" cat-file -e main:draft 2>/dev/null; then fail 'an unrelated commit was pushed'; fi
printf 'ok: a run with a current workflow pushes nothing\n'

git -C "$clone" push -q origin main
behind="$test_root/behind"
git clone -q git@github.com:me/fork.git "$behind"
git -C "$behind" reset -q --hard HEAD~
printf 'uncommitted\n' >"$behind/draft"
: >"$GH_CALLS"
if ACTIONS_ENABLED=false "$bash_path" "$subject" "$behind" >"$test_root/output" 2>&1; then
	fail 'a blocked fast-forward succeeded'
fi
[[ $(<"$GH_CALLS") != *'--method'* ]] || fail 'a blocked fast-forward changed the settings of the fork'
printf 'ok: a blocked fast-forward changes nothing\n'

PATH="${PATH#*:}" bash "$(dirname "$subject")/../tests/install-fork-sync-workflow/guards.sh"
