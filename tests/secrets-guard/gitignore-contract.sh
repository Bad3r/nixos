# shellcheck shell=bash
# modules/meta/script-tests.nix sets gitignore and secrets_guard, the two files under test.
# shellcheck disable=SC1090,SC2154
export HOME="$PWD/home"
mkdir -p "$HOME" repo
git -C repo init -q -b main
git -C repo config user.email contract@example.invalid
git -C repo config user.name "gitignore contract"
cp "$gitignore" repo/.gitignore
git -C repo add .gitignore
git -C repo commit -q -m "the committed .gitignore"

# One untracked probe per required pattern, plus the public key the
# block negates: presence in the deny list is what the parser
# asserts, and these assert the patterns still match something.
touch repo/probe.agekey repo/probe.key repo/probe.pem \
	repo/probe.p12 repo/probe.pfx repo/.env repo/.env.local \
	repo/id_probe repo/id_probe.pub \
	repo/decrypted_probe.yaml repo/probe.dec.txt

source "$secrets_guard"
rc=0
secrets_guard_paths repo >hits.bin 2>err.log || rc=$?
if [ "$rc" -ne 0 ]; then
	echo "the guard could not parse the committed .gitignore (rc $rc); its minimum set and that file have diverged" >&2
	cat err.log >&2
	exit 1
fi
tr '\0' '\n' <hits.bin >hits.txt
for probe in probe.agekey probe.key probe.pem probe.p12 probe.pfx \
	.env .env.local id_probe decrypted_probe.yaml probe.dec.txt; do
	if ! grep -qxF "$probe" hits.txt; then
		echo "the block no longer matches $probe, so a pattern the guard requires has changed meaning" >&2
		cat hits.txt >&2
		exit 1
	fi
done
if grep -qxF id_probe.pub hits.txt; then
	echo "the block's !id_*.pub negation no longer applies" >&2
	exit 1
fi
touch "$out"
