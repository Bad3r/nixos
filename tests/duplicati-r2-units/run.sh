#!/usr/bin/env bash
set -euo pipefail

# Runs the generated backup and verify scripts with the real duplicati-cli. The
# scripts always build S3 URLs, so an adapter swaps the destination for a local
# archive and passes every other argument through.
real_cli=$(command -v duplicati-cli)
test_root=$(mktemp -d)
trap 'rm -r "$test_root"' EXIT
mkdir -p "$test_root/bin" "$test_root/home" "$test_root/tmp" "$test_root/source" "$test_root/remote"

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	cat "$test_root/output" >&2 || true
	exit 1
}

printf '#!%s\n' "$(command -v bash)" >"$test_root/bin/cli"
cat >>"$test_root/bin/cli" <<'CLI'
set -euo pipefail
jq -cn --args '$ARGS.positional' -- "$@" >>"${TEST_CALLS:?}"
operation=$1
shift 2
# Backup credentials reach duplicati-cli through these; the local backend warns about them.
unset AUTH_USERNAME AUTH_PASSWORD
exec "${TEST_REAL_CLI:?}" "$operation" "file://${TEST_REMOTE:?}" "$@" --number-of-retries=0
CLI
chmod +x "$test_root/bin/cli"

# Redirect only the CLI call, which names a store path.
cli_call='/[^ ]*/bin/duplicati-cli "\$@" \|\| rc=\$\?'
for operation in backup verify; do
	subject=$(command -v "duplicati-r2-$operation-test-subject")
	[[ $(grep -Ec "^$cli_call$" "$subject") == 1 ]] || fail "$operation CLI call changed"
	sed -E "s#^$cli_call\$#\"\${TEST_CLI:?}\" \"\$@\" || rc=\$?#" "$subject" >"$test_root/$operation.sh"
done

cat >"$test_root/credentials" <<'ENV'
AWS_ACCESS_KEY_ID=synthetic-key
AWS_SECRET_ACCESS_KEY=synthetic-secret
R2_ACCOUNT_ID=test-account
DUPLICATI_PASSPHRASE=synthetic-passphrase
ENV
jq -n --arg root "$test_root" '{
  environmentFile: ($root + "/credentials"), bucket: "test-bucket", hostname: "test-host",
  targets: {photos: {
    path: ($root + "/source"),
    stateDir: ($root + "/state/photos"),
    extraArgs: ["", "--exclude=*.tmp", "--disable-module=console-password-input"]
  }}
}' >"$test_root/config.json"

run_unit() {
	local expected=$1 operation=$2 status=0
	: >"$test_root/calls"
	env -i PATH="$PATH" HOME="$test_root/home" TMPDIR="$test_root/tmp" \
		TEST_CLI="$test_root/bin/cli" TEST_REAL_CLI="$real_cli" \
		TEST_REMOTE="$test_root/remote" TEST_CALLS="$test_root/calls" \
		DUPLICATI_R2_CONFIG="$test_root/config.json" DUPLICATI_R2_TARGET=photos \
		DUPLICATI_R2_VERIFY_SAMPLES=50 DUPLICATI_R2_LOCK_DIR="$test_root/lock" \
		bash "$test_root/$operation.sh" >"$test_root/output" 2>&1 || status=$?
	[[ $status == "$expected" ]] || fail "$operation: expected status $expected, got $status"
}

run_unit 100 verify
grep -Fq 'Database file does not exist' "$test_root/output" || fail 'verify hid the missing database'
printf 'PASS verify without a database fails\n'

cp "$test_root/config.json" "$test_root/config.good"
set_extra_args() {
	jq --argjson args "$1" '.targets.photos.extraArgs = $args' "$test_root/config.good" >"$test_root/config.json"
}
for args in '"--exclude=*.tmp"' '{}' '[1]' '["--exclude=*.tmp",["nested"]]' '["--exclude=a\u0000b"]' false; do
	set_extra_args "$args"
	for operation in backup verify; do
		run_unit 1 "$operation"
		grep -Fq 'invalid extraArgs for target photos' "$test_root/output" || fail "$operation accepted extraArgs $args"
		[[ ! -s $test_root/calls ]] || fail "$operation called duplicati-cli with invalid extraArgs"
	done
done
set_extra_args '["--exclude=a\nb", "", "--exclude=*.tmp\n"]'
run_unit 100 verify
[[ $(jq -c '.[-2:]' "$test_root/calls") == '["--exclude=a\nb","--exclude=*.tmp\n"]' ]] || fail 'an extra argument was split'
mv "$test_root/config.good" "$test_root/config.json"
printf 'PASS extra arguments stay whole and invalid ones are refused\n'

for file in one two three; do
	head -c 200000 /dev/urandom >"$test_root/source/$file"
	run_unit 0 backup
done
backup_dest=$(jq -r '.[1]' "$test_root/calls")
printf 'PASS changed backups succeed\n'

run_unit 0 backup
grep -Fq 'Files changed: 0' "$test_root/output" || fail 'the unchanged backup changed files'
printf 'PASS an unchanged backup succeeds\n'

run_unit 0 verify
[[ $(jq -r '.[1]' "$test_root/calls") == "$backup_dest" ]] || fail 'verify and backup destinations differ'
# Three backups leave three dlist, dindex and dblock files each.
grep -Fq 'Examined 9 files and found no errors' "$test_root/output" || fail 'verify did not examine every volume'
printf 'PASS verify examines the requested number of samples\n'

exec 8>"$test_root/lock/photos.lock"
flock 8
run_unit 0 verify &
waiting=$!
for _ in {1..300}; do
	grep -Fq 'waiting for another operation on target photos' "$test_root/output" && break
	sleep 0.1
done
grep -Fq 'waiting for another operation on target photos' "$test_root/output" || fail 'verify did not wait'
[[ ! -s $test_root/calls ]] || fail 'verify ran while a backup held the database'
flock -u 8
wait "$waiting"
exec 8>&-
[[ $(stat -c %a "$test_root/lock") == 700 ]] || fail 'the lock is open to other users'
printf 'PASS verify waits for a running backup\n'

volumes=("$test_root/remote/"*.dblock.zip.aes)
printf 'damaged' | dd of="${volumes[0]}" bs=1 seek=5000 conv=notrunc status=none
run_unit 100 verify
grep -Fq "$(basename "${volumes[0]}")" "$test_root/output" || fail 'verify did not name the damaged volume'
printf 'PASS verify reports a damaged volume\n'

mv "$test_root/source" "$test_root/moved"
run_unit 100 backup
printf 'PASS a failed backup keeps its exit status\n'
