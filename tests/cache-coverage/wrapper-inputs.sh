# shellcheck shell=bash
# modules/meta/script-tests.nix sets cache_coverage, the package under test.
# shellcheck disable=SC2154
export HOME="$PWD/home"
mkdir -p "$HOME/repo"
git -C "$HOME/repo" init -q -b main
git -C "$HOME/repo" config user.email inputs@example.invalid
git -C "$HOME/repo" config user.name "wrapper inputs check"

# The ten patterns secrets_guard_paths requires under the heading,
# not the rest of the committed .gitignore: the parser fails
# closed on a thinned block, so a shorter fixture would test that
# branch instead of the scan.
printf '%s\n' \
	'# Secrets safety (defense-in-depth)' \
	'*.agekey' '*.key' '*.pem' '*.p12' '*.pfx' \
	'.env' '.env.*' 'id_*' 'decrypted_*' '*.dec.*' \
	>"$HOME/repo/.gitignore"
: >"$HOME/repo/flake.nix"
: >"$HOME/repo/flake.lock"
git -C "$HOME/repo" add .gitignore flake.nix flake.lock
git -C "$HOME/repo" commit -q -m "initial commit"
# Untracked and matched by id_*, so the scan has something to find.
: >"$HOME/repo/id_ed25519"

# --allow-dirty selects the path: ref, and the guard aborts before
# the script reads flake.lock or calls nix, so this reaches grep,
# awk and mktemp with no evaluation and no network. flake.nix and
# flake.lock only have to exist to clear the checks ahead of it.
#
# PATH is scrubbed because writeShellApplication exports
# "<runtimeInputs>:$PATH" rather than replacing it, so an ordinary
# run resolves a dropped tool from whatever the caller carried. grep
# went missing exactly that way until 0c10b942 caught it by hand,
# and it is the worst one to lose: the guard used to skip its
# discriminator silently rather than fail.
#
# Both a hit and an inoperative guard exit 2 here, since neither is
# a coverage result, so the exit code alone cannot tell them apart;
# stderr does.
set +e
env -i \
	HOME="$HOME" \
	TMPDIR="$PWD" \
	PATH=/nonexistent \
	"$cache_coverage"/bin/cache-coverage \
	--flake-dir "$HOME/repo" --allow-dirty \
	>stdout.log 2>stderr.log
rc=$?
set -e

if [ "$rc" -ne 2 ]; then
	echo "expected exit 2 from the guard abort, got $rc" >&2
	cat stderr.log >&2
	exit 1
fi
if ! grep -q 'id_ed25519' stderr.log; then
	echo "the guard did not name the untracked probe, so the scan did not run to completion" >&2
	cat stderr.log >&2
	exit 1
fi
if grep -q 'the secrets guard cannot run' stderr.log; then
	echo "the guard reported itself inoperative instead of scanning" >&2
	cat stderr.log >&2
	exit 1
fi
touch "$out"
