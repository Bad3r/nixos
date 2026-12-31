# shellcheck shell=bash
# modules/meta/script-tests.nix sets prune_old_stashes, the package under test.
# shellcheck disable=SC2154,SC2164
export HOME="$PWD/home"
mkdir -p "$HOME/repo"
git -C "$HOME/repo" init -q -b main
git -C "$HOME/repo" config user.email inputs@example.invalid
git -C "$HOME/repo" config user.name "wrapper inputs check"
: >"$HOME/repo/f"
git -C "$HOME/repo" add f
git -C "$HOME/repo" commit -q -m "initial commit"

# A dry run reaches git, date and flock, which is the whole of
# runtimeInputs. PATH is scrubbed so only the wrapper supplies them.
cd "$HOME/repo"
env -i \
	HOME="$HOME" \
	TMPDIR="$PWD" \
	XDG_RUNTIME_DIR="$PWD" \
	PATH=/nonexistent \
	"$prune_old_stashes"/bin/prune-old-stashes --age 1d
touch "$out"
