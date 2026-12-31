#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

worker="$(command -v git-mirror-sync-repo)"
docs_builder="$(command -v git-mirror-build-firefox-docs)"
test_root="$(mktemp -d)"
trap 'rm -r "$test_root"' EXIT
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$test_root/gitconfig"
export GIT_TERMINAL_PROMPT=0
export GIT_MIRROR_STAMP_NAME=.test-root-stamp
export GIT_MIRROR_MAX_BACKUPS=3

git config --global user.name 'Mirror sync test'
git config --global user.email mirror-test@example.invalid
git config --global commit.gpgsign false

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

new_case() {
	case_root="$test_root/$1"
	upstream="$case_root/upstream"
	export GIT_MIRROR_ROOT="$case_root/mirrors"
	spec="fixture/$1"
	mirror="$GIT_MIRROR_ROOT/fixture-$1"
	mkdir -p "$upstream" "$GIT_MIRROR_ROOT"
	touch "$GIT_MIRROR_ROOT/$GIT_MIRROR_STAMP_NAME"
	git -C "$upstream" init -q -b main
	printf 'initial\n' >"$upstream/source.txt"
	printf 'build/\n' >"$upstream/.gitignore"
	git -C "$upstream" add source.txt .gitignore
	git -C "$upstream" commit -qm initial
	git config --global "url.file://$upstream.insteadOf" "https://github.com/$spec.git"
	git clone -q "$upstream" "$mirror"
	git -C "$mirror" remote set-url origin "https://github.com/$spec.git"
	[[ $(git -C "$mirror" rev-parse HEAD) == "$(git -C "$upstream" rev-parse HEAD)" ]] || fail 'clone HEAD mismatch'
}

sync_ok() {
	"$worker" "$spec" >"$case_root/sync.log" 2>&1 || {
		cat "$case_root/sync.log" >&2
		fail 'mirror sync failed'
	}
	[[ $(git -C "$mirror" rev-parse HEAD) == "$(git -C "$upstream" rev-parse HEAD)" ]] || fail 'sync HEAD mismatch'
}

advance() {
	printf 'updated\n' >"$upstream/source.txt"
	git -C "$upstream" add source.txt
	git -C "$upstream" commit -qm update
}

new_case local-files
printf 'local instructions\n' >"$mirror/CLAUDE.md"
printf 'ignored instructions\n' >"$mirror/IGNORED.md"
printf 'IGNORED.md\n' >>"$mirror/.git/info/exclude"
printf 'odd filename\n' >"$mirror/"$'notes\nlocal.md'
mkdir -p "$mirror/build"
printf 'build cache\n' >"$mirror/build/cache"
advance
sync_ok
[[ $(cat "$mirror/CLAUDE.md") == 'local instructions' ]] || fail 'untracked instructions changed'
[[ $(cat "$mirror/IGNORED.md") == 'ignored instructions' ]] || fail 'ignored instructions changed'
[[ $(cat "$mirror/build/cache") == 'build cache' ]] || fail 'ignored build cache removed'
[[ $(cat "$mirror/"$'notes\nlocal.md') == 'odd filename' ]] || fail 'newline filename changed'
[[ -z $(git -C "$mirror" stash list) ]] || fail 'untracked-only checkout created a stash'
sync_ok
[[ -z $(git -C "$mirror" stash list) ]] || fail 'repeat sync created a stash'
git -C "$mirror" diff --exit-code -- .gitignore
printf '%s\n' 'ok: untracked and ignored files survive updates and repeated syncs'

printf 'local tracked edit\n' >"$mirror/source.txt"
printf 'staged addition\n' >"$mirror/staged.txt"
git -C "$mirror" add staged.txt
sync_ok
[[ $(cat "$mirror/source.txt") == updated ]] || fail 'tracked edit was not stashed'
[[ ! -e $mirror/staged.txt ]] || fail 'staged addition was not stashed'
[[ $(git -C "$mirror" show stash:source.txt) == 'local tracked edit' ]] || fail 'tracked edit missing from stash'
[[ $(git -C "$mirror" show stash:staged.txt) == 'staged addition' ]] || fail 'staged addition missing from stash'
[[ $(cat "$mirror/CLAUDE.md") == 'local instructions' ]] || fail 'stashing tracked edits removed instructions'
printf '%s\n' 'ok: tracked edits and staged additions are stashed without removing local files'

new_case detached
git -C "$mirror" checkout -q --detach
git -C "$upstream" branch -m trunk
advance
# The remote goes away as soon as the fetch has stored its branches.
cat >"$mirror/.git/hooks/reference-transaction" <<HOOK
#!$(command -v bash)
if [[ \$1 == committed && -d $upstream && \$(git rev-parse -q --verify refs/remotes/origin/trunk) == $(git -C "$upstream" rev-parse HEAD) ]]; then
	mv "$upstream" "$upstream-away"
fi
HOOK
chmod +x "$mirror/.git/hooks/reference-transaction"
"$worker" "$spec" >"$case_root/sync.log" 2>&1 || {
	cat "$case_root/sync.log" >&2
	fail 'a detached mirror was not updated without a connection'
}
[[ -d "$upstream-away" ]] || fail 'the remote did not go away'
mv "$upstream-away" "$upstream"
[[ $(git -C "$mirror" rev-parse HEAD) == "$(git -C "$upstream" rev-parse HEAD)" ]] || fail 'a detached mirror did not follow a renamed default branch'
printf '%s\n' 'ok: a detached mirror follows the default branch that the fetch found'

new_case diverged
printf 'local commit\n' >"$mirror/local.txt"
git -C "$mirror" add local.txt
git -C "$mirror" commit -qm local
local_head="$(git -C "$mirror" rev-parse HEAD)"
printf 'local instructions\n' >"$mirror/CLAUDE.md"
advance
sync_ok
backup="$(git -C "$mirror" for-each-ref --format='%(objectname)' refs/heads/git-mirror/)"
[[ $backup == "$local_head" ]] || fail 'diverged history was not backed up'
[[ $(cat "$mirror/CLAUDE.md") == 'local instructions' ]] || fail 'diverged sync removed instructions'
printf '%s\n' 'ok: diverged commits are backed up and local files remain'

for collision in untracked ignored local-directory local-file symlink; do
	new_case "$collision"
	before="$(git -C "$mirror" rev-parse HEAD)"
	case "$collision" in
	untracked | ignored)
		printf 'local instructions\n' >"$mirror/CLAUDE.md"
		if [[ $collision == ignored ]]; then
			printf 'CLAUDE.md\n' >>"$mirror/.git/info/exclude"
		fi
		printf 'upstream instructions\n' >"$upstream/CLAUDE.md"
		git -C "$upstream" add CLAUDE.md
		;;
	local-directory)
		mkdir "$mirror/notes"
		printf 'local instructions\n' >"$mirror/notes/CLAUDE.md"
		printf 'upstream file\n' >"$upstream/notes"
		git -C "$upstream" add notes
		;;
	local-file | symlink)
		printf 'local instructions\n' >"$case_root/local-content"
		if [[ $collision == symlink ]]; then
			ln -s "$case_root/local-content" "$mirror/notes"
		else
			cp "$case_root/local-content" "$mirror/notes"
		fi
		mkdir "$upstream/notes"
		printf 'upstream file\n' >"$upstream/notes/README.md"
		git -C "$upstream" add notes/README.md
		;;
	esac
	git -C "$upstream" commit -qm collision
	if "$worker" "$spec" >"$case_root/sync.log" 2>&1; then
		fail "$collision collision was accepted"
	fi
	grep -Fq 'refusing to overwrite local path' "$case_root/sync.log" || fail 'collision cause missing'
	[[ $(git -C "$mirror" rev-parse HEAD) == "$before" ]] || fail 'collision changed HEAD'
	git -C "$mirror" diff --exit-code --cached
	case "$collision" in
	untracked | ignored) local_path="$mirror/CLAUDE.md" ;;
	local-directory) local_path="$mirror/notes/CLAUDE.md" ;;
	*) local_path="$mirror/notes" ;;
	esac
	[[ $(cat "$local_path") == 'local instructions' ]] || fail 'collision overwrote local content'
	printf 'ok: %s collision preserves HEAD, index and local content\n' "$collision"
done

for collision in replaced-file replaced-file-deleted-upstream replaced-directory tracked-edit; do
	new_case "$collision"
	case "$collision" in
	replaced-file | replaced-file-deleted-upstream)
		printf 'upstream file\n' >"$upstream/notes"
		git -C "$upstream" add notes
		git -C "$upstream" commit -qm notes
		sync_ok
		if [[ $collision == replaced-file-deleted-upstream ]]; then
			git -C "$upstream" rm -q notes
			git -C "$upstream" commit -qm 'remove notes'
		fi
		rm "$mirror/notes"
		mkdir "$mirror/notes"
		local_path="$mirror/notes/CLAUDE.md"
		;;
	replaced-directory)
		mkdir "$upstream/notes"
		printf 'upstream file\n' >"$upstream/notes/README.md"
		git -C "$upstream" add notes/README.md
		git -C "$upstream" commit -qm notes
		sync_ok
		rm -r "$mirror/notes"
		local_path="$mirror/notes"
		;;
	tracked-edit)
		printf 'local tracked edit\n' >"$mirror/source.txt"
		printf 'upstream instructions\n' >"$upstream/CLAUDE.md"
		git -C "$upstream" add CLAUDE.md
		git -C "$upstream" commit -qm collision
		local_path="$mirror/CLAUDE.md"
		;;
	esac
	printf 'local instructions\n' >"$local_path"
	before="$(git -C "$mirror" rev-parse HEAD)"
	status_before="$(git -C "$mirror" status --porcelain --untracked-files=no)"
	if "$worker" "$spec" >"$case_root/sync.log" 2>&1; then
		fail "$collision collision was accepted"
	fi
	grep -Fq 'refusing to overwrite local path' "$case_root/sync.log" || fail 'collision cause missing'
	[[ $(git -C "$mirror" rev-parse HEAD) == "$before" ]] || fail 'collision changed HEAD'
	[[ -z $(git -C "$mirror" stash list) ]] || fail 'refused sync created a stash'
	[[ $(git -C "$mirror" status --porcelain --untracked-files=no) == "$status_before" ]] || fail 'refused sync changed tracked state'
	[[ $(cat "$local_path") == 'local instructions' ]] || fail 'refused sync removed local content'
	printf 'ok: %s collision is refused before stashing\n' "$collision"
done

new_case stale-locks
git -C "$upstream" branch topic
git -C "$mirror" fetch -q origin
git -C "$upstream" branch -D -q topic
touch -d '2 hours ago' "$mirror/.git/refs/remotes/origin/topic.lock"
touch "$mirror/.git/refs/remotes/origin/live.lock"
touch -d '2 hours ago' "$mirror/.git/logs/HEAD.lock"
touch -d '2 hours ago' "$mirror/.git/index.lock" "$mirror/.git/HEAD.lock" "$mirror/.git/packed-refs.lock" "$mirror/.git/packed-refs.new"
mkdir -p "$mirror/.git/objects/info/commit-graphs"
touch -d '2 hours ago' "$mirror/.git/objects/info/commit-graphs/commit-graph-chain.lock" "$mirror/.git/objects/pack/multi-pack-index.lock"
sync_ok
[[ ! -e $mirror/.git/refs/remotes/origin/topic.lock ]] || fail 'stale ref lock survived'
[[ ! -e $mirror/.git/logs/HEAD.lock ]] || fail 'stale reflog lock survived'
[[ ! -e $mirror/.git/index.lock ]] || fail 'stale index lock survived'
[[ ! -e $mirror/.git/HEAD.lock && ! -e $mirror/.git/packed-refs.lock ]] || fail 'stale HEAD or packed-refs lock survived'
[[ ! -e $mirror/.git/packed-refs.new ]] || fail 'stale packed-refs.new survived'
[[ -z $(find "$mirror/.git/objects" -name '*.lock') ]] || fail 'stale object lock survived'
[[ -e $mirror/.git/refs/remotes/origin/live.lock ]] || fail 'fresh ref lock removed'
git -C "$mirror" rev-parse --verify -q refs/remotes/origin/topic >/dev/null && fail 'pruned branch survived'
grep -Fq 'removed stale locks' "$case_root/sync.log" || fail 'stale lock removal not logged'
printf '%s\n' 'ok: stale ref and index locks are cleared and a fresh ref lock is kept'

new_case partial-packs
touch -d '2 days ago' "$mirror/.git/objects/pack/tmp_pack_stale" "$mirror/.git/objects/pack/tmp_idx_stale"
touch "$mirror/.git/objects/pack/tmp_pack_live"
sync_ok
[[ ! -e $mirror/.git/objects/pack/tmp_pack_stale && ! -e $mirror/.git/objects/pack/tmp_idx_stale ]] || fail 'partial pack survived'
[[ -e $mirror/.git/objects/pack/tmp_pack_live ]] || fail 'fresh partial pack removed'
grep -Fq 'removed partial packs' "$case_root/sync.log" || fail 'partial pack removal not logged'
printf '%s\n' 'ok: old partial packs are cleared and a fresh one is kept'

# The Nix sandbox refuses setgid bits.
sed 's/chmod g+s/true/; s/delay=15/delay=0/' "$worker" >"$test_root/worker"
chmod +x "$test_root/worker"
real_worker="$worker"
worker="$test_root/worker"
kill_in_checkout() {
	set -m
	"$worker" "$spec" >"$case_root/sync.log" 2>&1 &
	local pid=$!
	set +m
	# The sync flushes the filesystem first, which takes long next to other builds.
	for _ in {1..1200}; do
		[[ ! -e $case_root/stalled ]] || break
		sleep 0.1
	done
	[[ -e $case_root/stalled ]] || {
		cat "$case_root/sync.log" >&2
		fail 'the sync did not reach its checkout'
	}
	kill -KILL -- "-$pid"
	wait "$pid" 2>/dev/null || true
}

new_case interrupted-clone
rm -r "$mirror"
printf '*.txt filter=stall\n' >"$upstream/.gitattributes"
printf 'last\n' >"$upstream/zz-last"
git -C "$upstream" add .gitattributes zz-last
git -C "$upstream" commit -qm attributes
git -C "$upstream" branch gone
git config --global filter.stall.smudge "touch '$case_root/stalled'; sleep 60; cat"
kill_in_checkout
git config --global --remove-section filter.stall
partial="$GIT_MIRROR_ROOT/.partial-${mirror##*/}"
: >"$partial/.git/index"
touch "$partial/.git/HEAD.lock" "$partial/.git/refs/heads/main.lock" "$partial/.git/packed-refs.new"
git -C "$upstream" branch -qD gone
sync_ok
[[ -z $(git -C "$mirror" status --porcelain) ]] || fail 'the mirror is incomplete after an interrupted clone'
[[ $(ls -A "$GIT_MIRROR_ROOT") == "$GIT_MIRROR_STAMP_NAME"$'\n'"${mirror##*/}" ]] || fail 'a partial clone was left behind'
if grep -Fq 'Cloning into' "$case_root/sync.log"; then fail 'an interrupted checkout repeated the download'; fi
[[ ! -e $mirror/.git/git-mirror-downloaded ]] || fail 'the download mark was left behind'
sync_ok
printf '%s\n' 'ok: an interrupted first checkout is resumed'

new_case interrupted-update
printf '*.slow filter=stall\n' >"$mirror/.git/info/attributes"
printf 'local instructions\n' >"$mirror/CLAUDE.md"
mkdir "$upstream/added"
printf 'added\n' >"$upstream/added/a[1].txt"
printf 'last\n' >"$upstream/zz.slow"
git -C "$upstream" add added zz.slow
advance
git config --global filter.stall.smudge "touch '$case_root/stalled'; sleep 60; cat"
kill_in_checkout
git config --global --remove-section filter.stall
[[ -e "$mirror/added/a[1].txt" ]] || fail 'the killed update wrote no file'
rm "$mirror/.git/index.lock"
printf 'edited since\n' >"$mirror/added/a[1].txt"
printf 'moved on\n' >"$upstream/added/a[1].txt"
git -C "$upstream" commit -qam 'move on'
sync_ok
[[ $(<"$mirror/added/a[1].txt") == 'moved on' ]] || fail 'the interrupted update was not finished'
[[ $(git -C "$mirror" show 'stash:added/a[1].txt') == 'edited since' ]] || fail 'an edit made after the interruption was lost'
[[ $(<"$mirror/CLAUDE.md") == 'local instructions' ]] || fail 'the interrupted update removed instructions'
[[ ! -e $mirror/.git/git-mirror-update ]] || fail 'the update mark was left behind'
sync_ok
[[ $(git -C "$mirror" stash list | wc -l) == 1 ]] || fail 'the finished update was stashed again'
printf '%s\n' 'ok: an interrupted update is finished by the next sync'

# Git converts files by the new .gitattributes before it writes that file.
new_case interrupted-before-attributes
printf 'old\n' >"$upstream/.changed"
printf '*.txt text\n' >"$upstream/.gitattributes"
git -C "$upstream" add .changed .gitattributes
git -C "$upstream" commit -qm changed
sync_ok
printf '*.slow filter=stall\n' >"$mirror/.git/info/attributes"
printf '*.txt text\n.added eol=crlf\n.changed eol=crlf\n' >"$upstream/.gitattributes"
printf 'new\n' | tee "$upstream/.added" >"$upstream/.changed"
printf 'last\n' >"$upstream/.d.slow"
git -C "$upstream" add .
git -C "$upstream" commit -qm attributes
git config --global filter.stall.smudge "touch '$case_root/stalled'; sleep 60; cat"
kill_in_checkout
git config --global --remove-section filter.stall
[[ $(<"$mirror/.added") == $'new\r' && $(<"$mirror/.changed") == $'new\r' ]] || fail 'the killed update converted no file'
[[ $(<"$mirror/.gitattributes") == '*.txt text' ]] || fail 'the update was killed too late'
rm "$mirror/.git/index.lock"
sync_ok
[[ -z $(git -C "$mirror" stash list) ]] || fail 'files that the update converted were stashed'
[[ -z $(git -C "$mirror" status --porcelain) ]] || fail 'the mirror is incomplete after an early kill'
printf '%s\n' 'ok: an update killed before its .gitattributes is finished'

new_case broken-first-commit
rm -r "$mirror"
git config --global filter.missing.clean cat
printf '*.txt filter=missing\n' >"$upstream/.gitattributes"
printf 'renamed later\n' >"$upstream/aaa"
git -C "$upstream" add .gitattributes aaa
git -C "$upstream" commit -qm attributes
git config --global filter.missing.required true
git config --global filter.missing.smudge "grep -v initial"
if "$worker" "$spec" >"$case_root/sync.log" 2>&1; then fail 'the broken commit was checked out'; fi
[[ -e $GIT_MIRROR_ROOT/.partial-${mirror##*/}/aaa ]] || fail 'the broken commit wrote no file'
git -C "$upstream" mv aaa bbb
advance
sync_ok
git config --global --remove-section filter.missing
if grep -Fq 'Cloning into' "$case_root/sync.log"; then fail 'a new upstream commit repeated the download'; fi
[[ $(<"$mirror/source.txt") == updated ]] || fail 'the fixed commit was not checked out'
[[ -z $(git -C "$mirror" status --porcelain) ]] || fail 'the mirror is incomplete after a broken commit'
printf '%s\n' 'ok: a first checkout moves on to the commit that upstream fixed'

new_case stopped-before-first-write
mkdir "$upstream/real"
printf 'behind the link\n' >"$upstream/real/file"
ln -s real "$upstream/linked"
printf 'named like a revision\n' >"$upstream/HEAD"
git -C "$upstream" add real linked HEAD
git -C "$upstream" commit -qm link
sync_ok
rm "$upstream/linked"
mkdir "$upstream/linked"
printf 'upstream file\n' >"$upstream/linked/file"
printf 'upstream file\n' >"$upstream/added"
git -C "$upstream" add linked added
git -C "$upstream" commit -qm 'link to directory'
git -C "$upstream" rev-parse HEAD >"$mirror/.git/git-mirror-update"
printf 'staged\n' >"$mirror/added"
git -C "$mirror" add added
printf 'edited since\n' >"$mirror/added"
sync_ok
[[ $(<"$mirror/linked/file") == 'upstream file' ]] || fail 'the link was not replaced'
[[ $(git -C "$mirror" show 'stash^2:added') == staged ]] || fail 'a staged version was lost'
[[ $(git -C "$mirror" show stash:added) == 'edited since' ]] || fail 'an unstaged edit was lost'
[[ -z $(git -C "$mirror" status --porcelain) ]] || fail 'the mirror is incomplete after an early stop'
printf '%s\n' 'ok: an update stopped before its first write is finished'

new_case failing-update
printf 'file\n' >"$upstream/swapped"
git -C "$upstream" add swapped
git -C "$upstream" commit -qm swapped
printf 'tracked edit\n' >"$mirror/source.txt"
sync_ok
git -C "$mirror" commit -q --allow-empty -m 'local commit'
printf '*.bad filter=broken\n' >"$mirror/.git/info/attributes"
printf 'added\n' >"$upstream/added"
printf 'broken\n' >"$upstream/zz.bad"
printf 'changed\n' >"$upstream/source.txt"
# The update replaces a file with a directory that stays empty.
rm "$upstream/swapped"
mkdir "$upstream/swapped"
printf 'broken\n' >"$upstream/swapped/zz.bad"
# Cut-off files are compared as the update's own .gitattributes writes them.
printf 'added eol=crlf\n' >"$upstream/.gitattributes"
git -C "$upstream" add .
git -C "$upstream" commit -qm broken
git config --global filter.broken.required true
git config --global filter.broken.smudge false
for run in {1..5}; do
	[[ $run != 2 ]] || printf 'later edit\n' >"$mirror/source.txt"
	# A full disk cuts off the file that git writes.
	[[ $run == 1 ]] || printf 'added\r' >"$mirror/added"
	# Names and equal stashes of one second are the same.
	sleep 1
	if "$worker" "$spec" >"$case_root/sync.log" 2>&1; then fail 'the broken update succeeded'; fi
	grep -Fq 'update failed' "$case_root/sync.log" || fail "$(<"$case_root/sync.log")"
done
[[ $(<"$mirror/added") == $'added\r' ]] || fail 'the broken update wrote no file'
git config --global --remove-section filter.broken
[[ $(git -C "$mirror" stash list | wc -l) == 2 ]] || fail 'failing updates were stashed'
[[ $(git -C "$mirror" show 'stash@{0}:source.txt') == 'later edit' ]] || fail 'an edit made between failing updates was lost'
[[ $(git -C "$mirror" show 'stash@{1}:source.txt') == 'tracked edit' ]] || fail 'failing updates pushed out a tracked edit'
[[ $(git -C "$mirror" for-each-ref 'refs/heads/git-mirror/backup-*' | wc -l) == 1 ]] || fail 'failing updates repeated the backup branch'
sync_ok
[[ -z $(git -C "$mirror" status --porcelain) ]] || fail 'the mirror is incomplete after failing updates'
printf '%s\n' 'ok: an update that keeps failing keeps earlier stashes and backups'

new_case locked-branch
printf 'file\n' >"$upstream/aa"
git -C "$upstream" add aa
git -C "$upstream" commit -qm file
sync_ok
rm "$upstream/aa"
mkdir "$upstream/aa"
printf 'nested\n' >"$upstream/aa/file"
git -C "$upstream" add -A
git -C "$upstream" commit -qm directory
touch "$mirror/.git/refs/heads/main.lock"
if "$worker" "$spec" >"$case_root/sync.log" 2>&1; then fail 'the branch moved despite its lock'; fi
[[ -f $mirror/aa/file ]] || fail 'the locked branch stopped the update early'
rm "$mirror/.git/refs/heads/main.lock"
cp -r "$mirror" "$case_root/before"
sync_ok
[[ -z $(git -C "$mirror" stash list) ]] || fail 'an update that only lacked its branch was stashed'
[[ -z $(git -C "$mirror" status --porcelain) ]] || fail 'the mirror is incomplete after a locked branch'
printf '%s\n' 'ok: an update that did not move its branch is finished'

rm -r "$mirror"
mv "$case_root/before" "$mirror"
printf 'staged since\n' >"$mirror/source.txt"
printf 'staged since\n' >"$mirror/aa/file"
git -C "$mirror" add source.txt aa/file
sync_ok
[[ $(git -C "$mirror" stash show --name-only stash) == $'aa/file\nsource.txt' ]] || fail 'the update was stashed with what was staged since'
[[ $(git -C "$mirror" show stash:aa/file) == 'staged since' ]] || fail 'an edit staged after the update was lost'
[[ -z $(git -C "$mirror" status --porcelain) ]] || fail 'the mirror is incomplete after a staged edit'
printf '%s\n' 'ok: an update is finished although something was staged since'

new_case committed-since
advance
touch "$mirror/.git/refs/heads/main.lock"
if "$worker" "$spec" >"$case_root/sync.log" 2>&1; then fail 'the branch moved despite its lock'; fi
rm "$mirror/.git/refs/heads/main.lock"
printf 'committed since\n' >"$mirror/source.txt"
git -C "$mirror" commit -qam 'local commit'
saved="$(git -C "$mirror" rev-parse HEAD)"
printf 'staged since\n' >"$mirror/source.txt"
git -C "$mirror" add source.txt
sync_ok
[[ -n $(git -C "$mirror" for-each-ref --points-at "$saved" 'refs/heads/git-mirror/backup-*') ]] || fail 'a commit made after the stopped update is on no branch'
[[ $(git -C "$mirror" show stash:source.txt) == 'staged since' ]] || fail 'an edit staged after that commit was lost'
[[ $(<"$mirror/source.txt") == updated ]] || fail 'the update after a local commit was not finished'
[[ -z $(git -C "$mirror" status --porcelain) ]] || fail 'the mirror is incomplete after a local commit'
printf '%s\n' 'ok: a commit made after a stopped update is backed up'

new_case checked-out-backup
git -C "$mirror" commit -q --allow-empty -m 'local commit'
advance
sync_ok
backup="$(git -C "$mirror" for-each-ref --format='%(refname:short)' 'refs/heads/git-mirror/backup-*')"
git -C "$mirror" checkout -q "$backup"
saved="$(git -C "$mirror" rev-parse HEAD)"
# Backups of one second have the same name.
sleep 1
sync_ok
[[ -n $(git -C "$mirror" for-each-ref --points-at "$saved" 'refs/heads/git-mirror/backup-*') ]] || fail 'the commits of a checked-out backup are on no branch'
printf '%s\n' 'ok: the commits of a checked-out backup branch are backed up again'

new_case interrupted-file-directory
printf 'file\n' >"$upstream/aa"
printf 'file\n' >"$upstream/bb"
ln -s source.txt "$upstream/cc"
mkdir "$upstream/dd"
printf 'nested\n' >"$upstream/dd/file"
git -C "$upstream" add .
git -C "$upstream" commit -qm files
sync_ok
printf '*.slow filter=stall\n' >"$mirror/.git/info/attributes"
rm -r "$upstream"/{aa,bb,cc,dd}
mkdir "$upstream"/{aa,bb,cc}
printf 'nested\n' | tee "$upstream"/{aa,bb,cc}/file >/dev/null
printf 'file\n' >"$upstream/dd"
printf 'last\n' >"$upstream/zz.slow"
git -C "$upstream" add -A
git -C "$upstream" commit -qm 'swap files and directories'
git config --global filter.stall.smudge "touch '$case_root/stalled'; sleep 60; cat"
kill_in_checkout
git config --global --remove-section filter.stall
[[ -f $mirror/aa/file && -f $mirror/dd ]] || fail 'the killed update wrote no file'
rm "$mirror/.git/index.lock"
printf 'edited since\n' >"$mirror/bb/file"
printf 'nes' >"$mirror/aa/file"
if "$worker" "$spec" >"$case_root/sync.log" 2>&1; then fail 'an edited file in a new directory was replaced'; fi
grep -Fq "refusing to overwrite local path 'bb/file'" "$case_root/sync.log" || fail "$(<"$case_root/sync.log")"
[[ $(<"$mirror/bb/file") == 'edited since' ]] || fail 'an edited file in a new directory was lost'
rm -r "$mirror/bb"
sync_ok
[[ -z $(git -C "$mirror" status --porcelain) ]] || fail 'the mirror is incomplete after swapped files and directories'
printf '%s\n' 'ok: an interrupted swap of files and directories is finished'

new_case failed-checkout
rm -r "$mirror"
printf '*.txt filter=flaky\n' >"$upstream/.gitattributes"
git -C "$upstream" add .gitattributes
git -C "$upstream" commit -qm attributes
git config --global filter.flaky.required true
git config --global filter.flaky.smudge "test -e '$case_root/failed' || { touch '$case_root/failed'; exit 1; }; cat"
sync_ok
git config --global --remove-section filter.flaky
grep -Fq 'checkout failed (attempt 1/3)' "$case_root/sync.log" || fail 'the first checkout did not fail'
[[ $(grep -Fc 'Cloning into' "$case_root/sync.log") == 1 ]] || fail 'a failed checkout repeated the download'
[[ -z $(git -C "$mirror" status --porcelain) ]] || fail 'the mirror is incomplete after a failed checkout'
printf '%s\n' 'ok: a failed first checkout is repeated without a second download'
worker="$real_worker"

add_gitlink() {
	git -C "$upstream" update-index --add --cacheinfo "160000,$(git -C "$upstream" rev-parse HEAD),$1"
}

new_case submodule-removed
add_gitlink sub
git -C "$upstream" commit -qm submodule
sync_ok
mkdir -p "$mirror/sub"
printf 'local instructions\n' >"$mirror/sub/CLAUDE.md"
add_gitlink sub
git -C "$upstream" commit -qm 'submodule bump'
sync_ok
[[ $(cat "$mirror/sub/CLAUDE.md") == 'local instructions' ]] || fail 'gitlink bump removed local content'
git -C "$upstream" rm -q --cached sub
printf 'upstream file\n' >"$upstream/sub"
git -C "$upstream" add sub
git -C "$upstream" commit -qm 'submodule to file'
before="$(git -C "$mirror" rev-parse HEAD)"
if "$worker" "$spec" >"$case_root/sync.log" 2>&1; then
	fail 'populated submodule replacement was accepted'
fi
grep -Fq "refusing to overwrite local path 'sub/CLAUDE.md'" "$case_root/sync.log" || fail 'submodule collision cause missing'
[[ $(git -C "$mirror" rev-parse HEAD) == "$before" ]] || fail 'submodule collision changed HEAD'
[[ $(cat "$mirror/sub/CLAUDE.md") == 'local instructions' ]] || fail 'submodule replacement removed local content'
printf '%s\n' 'ok: populated submodules survive gitlink bumps and block their replacement'

new_case stopped-ignored-submodule
printf '[submodule "sub"]\n\tpath = sub\n\turl = %s\n\tignore = all\n' "$upstream" >"$upstream/.gitmodules"
git -C "$upstream" add .gitmodules
add_gitlink sub
git -C "$upstream" commit -qm submodule
sync_ok
add_gitlink sub
git -C "$upstream" commit -qm 'submodule bump'
printf '%s %s\n' "$(git -C "$upstream" rev-parse HEAD)" "$(git -C "$mirror" rev-parse HEAD)" >"$mirror/.git/git-mirror-update"
sync_ok
[[ -z $(git -C "$mirror" stash list) ]] || fail 'the bump of an ignored submodule was stashed'
git -C "$mirror" diff-index --cached --quiet --ignore-submodules=none HEAD -- || fail 'the bump of an ignored submodule was not finished'
printf '%s\n' 'ok: a stopped bump of an ignored submodule is finished'

worker="$test_root/worker"
new_case interrupted-submodule-directory
add_gitlink sub
git -C "$upstream" commit -qm submodule
sync_ok
printf '*.slow filter=stall\n' >"$mirror/.git/info/attributes"
git -C "$upstream" rm -q --cached sub
mkdir "$upstream/sub"
printf 'upstream file\n' >"$upstream/sub/README.md"
printf 'last\n' >"$upstream/sub/zz.slow"
git -C "$upstream" add sub
git -C "$upstream" commit -qm 'submodule directory'
git config --global filter.stall.smudge "touch '$case_root/stalled'; sleep 60; cat"
kill_in_checkout
git config --global --remove-section filter.stall
[[ -e $mirror/sub/README.md ]] || fail 'the killed update wrote no file'
rm "$mirror/.git/index.lock"
sync_ok
[[ -z $(git -C "$mirror" status --porcelain) ]] || fail 'the mirror is incomplete after the interrupted conversion'
printf '%s\n' 'ok: an interrupted conversion of a submodule to a directory is finished'
worker="$real_worker"

for conversion in removal directory; do
	new_case "submodule-$conversion"
	add_gitlink sub
	git -C "$upstream" commit -qm submodule
	sync_ok
	mkdir -p "$mirror/sub"
	printf 'local instructions\n' >"$mirror/sub/CLAUDE.md"
	git -C "$upstream" rm -q --cached sub
	if [[ $conversion == directory ]]; then
		mkdir "$upstream/sub"
		printf 'upstream file\n' >"$upstream/sub/README.md"
		git -C "$upstream" add sub/README.md
	fi
	git -C "$upstream" commit -qm "submodule $conversion"
	sync_ok
	[[ $(cat "$mirror/sub/CLAUDE.md") == 'local instructions' ]] || fail "submodule $conversion removed local content"
	printf 'ok: submodule %s updates and keeps local files\n' "$conversion"
done

new_case submodule-added
mkdir "$mirror/vendor"
printf 'local build\n' >"$mirror/vendor/local"
printf 'vendor/\n' >>"$mirror/.git/info/exclude"
add_gitlink vendor
git -C "$upstream" commit -qm submodule
sync_ok
[[ $(cat "$mirror/vendor/local") == 'local build' ]] || fail 'new gitlink removed local content'
printf '%s\n' 'ok: a new gitlink over a local directory updates and keeps its files'

mkdir -p "$test_root/firefox"
cd "$test_root/firefox"
touch .test-root-stamp
git init -q -b main
printf '#!%s\n' "$(command -v bash)" >mach
cat >>mach <<'MACH'
set -euo pipefail
while [[ $# -gt 0 ]]; do
  if [[ $1 == --outdir ]]; then
    outdir="$2"
    shift
  fi
  shift
done
mkdir -p "$outdir/html"
if [[ -n ${TEST_MACH_FAIL:-} ]]; then
  printf 'half a page\n' >"$outdir/html/index.html"
  exit 1
fi
printf 'generated documentation\n' >"$outdir/html/index.html"
MACH
chmod +x mach
printf 'tracked source\n' >source.txt
git add mach source.txt
git commit -qm 'Firefox docs fixture'
printf 'local instructions\n' >CLAUDE.md
"$docs_builder" >docs.log 2>&1 || {
	cat docs.log >&2
	fail 'local instructions blocked Firefox docs'
}
[[ -s current/index.html ]] || fail 'Firefox docs were not published'
printf 'tracked edit\n' >source.txt
if "$docs_builder" >docs.log 2>&1; then
	fail 'Firefox docs accepted tracked edits'
fi
grep -Fq 'refusing to build from a dirty Firefox checkout' docs.log || fail 'tracked edit refusal missing'
printf '%s\n' 'ok: Firefox docs allow local instructions and reject tracked edits'
git checkout -q source.txt

docs_published() {
	[[ $(readlink current) == *"/$1/html" && $(<current/index.html) == 'generated documentation' ]]
}
published="$(git rev-parse HEAD)"

# Without its mark, the published revision is built again.
mv last-built-revision mark
if TEST_MACH_FAIL=1 "$docs_builder" >docs.log 2>&1; then
	fail 'a failed Firefox docs build was accepted'
fi
docs_published "$published" || fail 'a failed rebuild changed the published Firefox docs'
printf '%s\n' 'ok: a failed rebuild of the published revision leaves it alone'

for attempt in 1 2 3; do
	git commit -q --allow-empty -m "attempt $attempt"
	if TEST_MACH_FAIL=1 "$docs_builder" >docs.log 2>&1; then
		fail 'a failed Firefox docs build was accepted'
	fi
	docs_published "$published" || fail 'failed builds removed the published Firefox docs'
	trees="$(find revisions -mindepth 1 -maxdepth 1 | wc -l)"
	[[ $trees -le 2 ]] || fail "failed Firefox docs builds left $trees trees"
done
printf '%s\n' 'ok: failed Firefox docs builds keep the published docs and do not pile up'

# Dates in the future are what a clock that stepped back leaves.
for old in old1 old2 old3; do
	mkdir "revisions/$old"
	touch -d '+1 hour' "revisions/$old"
done
git commit -q --allow-empty -m 'good build'
for run in first repeated rebuilt; do
	[[ $run != rebuilt ]] || mv last-built-revision mark
	"$docs_builder" >docs.log 2>&1 || fail "the $run run of a good Firefox docs build failed"
	docs_published "$(git rev-parse HEAD)" || fail "the $run run removed the new Firefox docs"
	trees="$(find revisions -mindepth 1 -maxdepth 1 | wc -l)"
	[[ $trees -eq 3 ]] || fail "the $run run kept $trees Firefox docs trees"
done
printf '%s\n' 'ok: Firefox docs with an old date are not pruned while they are published'
