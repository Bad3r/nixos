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
if [[ -n ${TEST_PASSPHRASE_OUT:-} ]]; then
  printf '%s' "${PASSPHRASE:-}" >"$TEST_PASSPHRASE_OUT"
fi
if [[ -n ${TEST_ENV_OUT:-} ]]; then
  jq -n \
    --arg aws_region "${AWS_REGION-__UNSET__}" \
    --arg aws_endpoint_url "${AWS_ENDPOINT_URL-__UNSET__}" \
    --arg custom_test_var "${CUSTOM_TEST_VAR-__UNSET__}" \
    '{AWS_REGION: $aws_region, AWS_ENDPOINT_URL: $aws_endpoint_url, CUSTOM_TEST_VAR: $custom_test_var}' >"$TEST_ENV_OUT"
fi
operation=$1
shift 2
# Backup credentials reach duplicati-cli through these; the local backend warns about them.
unset AUTH_USERNAME AUTH_PASSWORD
exec "${TEST_REAL_CLI:?}" "$operation" "file://${TEST_REMOTE:?}" "$@" --number-of-retries=0
CLI
chmod +x "$test_root/bin/cli"

# Redirect only the CLI, which is a store path.
for operation in backup verify; do
	subject=$(command -v "duplicati-r2-$operation-test-subject")
	[[ $(grep -c '^duplicati_cli=/[^ ]*/bin/duplicati-cli$' "$subject") == 1 ]] || fail "$operation CLI path changed"
	[[ $(grep -c /bin/duplicati-cli "$subject") == 1 ]] || fail "$operation calls another CLI path"
	sed "s#^duplicati_cli=.*#duplicati_cli=\${TEST_CLI:?}#" "$subject" >"$test_root/$operation.sh"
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
	local extra_env=()
	if [[ -v TEST_AWS_ENDPOINT_URL ]]; then
		extra_env+=("AWS_ENDPOINT_URL=$TEST_AWS_ENDPOINT_URL")
	fi
	: >"$test_root/calls"
	env -i "${extra_env[@]}" PATH="$PATH" HOME="$test_root/home" TMPDIR="$test_root/tmp" \
		LC_ALL="${TEST_LC_ALL:-C}" \
		TEST_CLI="$test_root/bin/cli" TEST_REAL_CLI="$real_cli" \
		TEST_REMOTE="$test_root/remote" TEST_CALLS="$test_root/calls" \
		DUPLICATI_R2_CONFIG="$test_root/config.json" DUPLICATI_R2_TARGET=photos \
		DUPLICATI_R2_VERIFY_SAMPLES=50 DUPLICATI_R2_LOCK_DIR="$test_root/lock" \
		TEST_PASSPHRASE_OUT="${TEST_PASSPHRASE_OUT:-}" \
		TEST_ENV_OUT="${TEST_ENV_OUT:-}" \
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

# Credentials with shell metacharacters, outer quotes, and exports are parsed literally.
cp "$test_root/credentials" "$test_root/credentials.good"
literal_pw="a\$UNBOUND\\b'c;touch $test_root/pwned \$(exit 9)"
cat >"$test_root/credentials" <<ENV
AWS_ACCESS_KEY_ID=synthetic-key
AWS_SECRET_ACCESS_KEY=synthetic-secret
R2_ACCOUNT_ID=test-account
DUPLICATI_PASSPHRASE=$literal_pw
ENV
: >"$test_root/passphrase"
TEST_PASSPHRASE_OUT="$test_root/passphrase" run_unit 100 verify
[[ ! -e $test_root/pwned ]] || fail 'env file executed shell metacharacters'
[[ $(cat "$test_root/passphrase") == "$literal_pw" ]] || fail 'env file altered DUPLICATI_PASSPHRASE'

for quoted_pw in '"my"pass"' "'wrapped'" '""' '  blanks  '; do
	cat >"$test_root/credentials" <<ENV
AWS_ACCESS_KEY_ID=synthetic-key
AWS_SECRET_ACCESS_KEY=synthetic-secret
R2_ACCOUNT_ID=test-account
DUPLICATI_PASSPHRASE=$quoted_pw
ENV
	: >"$test_root/passphrase"
	TEST_PASSPHRASE_OUT="$test_root/passphrase" run_unit 100 verify
	[[ $(cat "$test_root/passphrase") == "$quoted_pw" ]] || fail "env file altered quoted passphrase $quoted_pw"
done

# A passphrase of only blanks counts as missing.
for blank_pw in '' '   ' $' \t '; do
	cat >"$test_root/credentials" <<ENV
AWS_ACCESS_KEY_ID=synthetic-key
AWS_SECRET_ACCESS_KEY=synthetic-secret
R2_ACCOUNT_ID=test-account
DUPLICATI_PASSPHRASE=$blank_pw
ENV
	for operation in backup verify; do
		run_unit 1 "$operation"
		grep -Fq 'DUPLICATI_PASSPHRASE missing' "$test_root/output" || fail "$operation did not report a blank passphrase"
		[[ ! -s $test_root/calls ]] || fail "$operation called duplicati-cli with a blank passphrase"
	done
done
printf 'PASS a blank passphrase is refused\n'

cat >"$test_root/credentials" <<'ENV'
AWS_ACCESS_KEY_ID=synthetic-key
AWS_SECRET_ACCESS_KEY=synthetic-secret
DUPLICATI_PASSPHRASE=synthetic-passphrase
export AWS_REGION=  weur  
export AWS_ENDPOINT_URL=https://aws.example
export CUSTOM_TEST_VAR=hello
ENV
: >"$test_root/env.json"
TEST_ENV_OUT="$test_root/env.json" run_unit 100 verify
jq -e '.AWS_REGION == "weur" and .AWS_ENDPOINT_URL == "https://aws.example" and .CUSTOM_TEST_VAR == "hello"' \
	"$test_root/env.json" >/dev/null || fail "env file dropped exported variables: $(cat "$test_root/env.json")"

printf 'not a dotenv assignment\n' >>"$test_root/credentials"
run_unit 1 verify
grep -Fq 'malformed line in environment file' "$test_root/output" || fail 'malformed env line was not reported'
[[ ! -s $test_root/calls ]] || fail 'verify ran with malformed env file'

cp "$test_root/credentials.good" "$test_root/credentials"
printf 'café=val\n' >>"$test_root/credentials"
run_unit 1 verify
grep -Fq 'malformed line in environment file' "$test_root/output" || fail 'non-ASCII env key was not rejected'
if [[ -z $(LC_ALL=en_US.UTF-8 bash --norc --noprofile -n /dev/null 2>&1) ]]; then
	TEST_LC_ALL=en_US.UTF-8 run_unit 1 verify
	grep -Fq 'malformed line in environment file' "$test_root/output" || fail 'non-ASCII env key was not rejected under en_US.UTF-8'
	cp "$test_root/credentials.good" "$test_root/credentials"
	printf 'export café=val\n' >>"$test_root/credentials"
	TEST_LC_ALL=en_US.UTF-8 run_unit 1 verify
	grep -Fq 'malformed line in environment file' "$test_root/output" || fail 'exported non-ASCII env key was not rejected under en_US.UTF-8'
else
	printf 'SKIP en_US.UTF-8 non-ASCII env key check (locale unavailable)\n'
fi
mv "$test_root/credentials.good" "$test_root/credentials"
printf 'PASS env file is parsed literally, preserves exports and quotes, and rejects malformed lines\n'

# URL-only endpoints populate s3-server-name, and missing endpoints fail closed.
cp "$test_root/credentials" "$test_root/credentials.good"
for endpoint in \
	'R2_S3_ENDPOINT_URL=https://url.example|url.example' \
	'R2_S3_ENDPOINT_URL=https://url.example/path|url.example' \
	'R2_S3_ENDPOINT_URL=HTTPS://url.example/path|url.example' \
	'R2_S3_ENDPOINT_URL=HTTP://url.example/path|url.example' \
	'R2_S3_ENDPOINT_URL=https://url.example?foo=bar|url.example' \
	'R2_S3_ENDPOINT_URL=https://url.example#frag|url.example' \
	'R2_S3_ENDPOINT_URL=https://url.example:8443/path|url.example:8443' \
	'R2_S3_ENDPOINT_URL=https://[::1]:8443/path|[::1]:8443' \
	'R2_S3_ENDPOINT_URL=https://url.example   |url.example' \
	'R2_S3_ENDPOINT_URL=   https://url.example   |url.example' \
	'AWS_ENDPOINT_URL=https://aws.example|aws.example'; do
	endpoint_line="${endpoint%%|*}"
	cat >"$test_root/credentials" <<ENV
AWS_ACCESS_KEY_ID=synthetic-key
AWS_SECRET_ACCESS_KEY=synthetic-secret
DUPLICATI_PASSPHRASE=synthetic-passphrase
$endpoint_line
ENV
	expected_host="${endpoint#*|}"
	for operation in backup verify; do
		: >"$test_root/env.json"
		TEST_ENV_OUT="$test_root/env.json" run_unit 100 "$operation"
		dest=$(jq -r '.[1]' "$test_root/calls")
		[[ $dest == *"&s3-server-name=$expected_host" ]] || fail "$operation omitted s3-server-name=$expected_host: $dest"
		if [[ $endpoint_line == 'R2_S3_ENDPOINT_URL='*'url.example   ' ]]; then
			jq -e '.AWS_ENDPOINT_URL == "https://url.example"' "$test_root/env.json" >/dev/null ||
				fail "$operation did not trim AWS_ENDPOINT_URL: $(cat "$test_root/env.json")"
		fi
	done
done
# Exported and inherited AWS_ENDPOINT_URL values are trimmed before reaching duplicati-cli.
cat >"$test_root/credentials" <<ENV
AWS_ACCESS_KEY_ID=synthetic-key
AWS_SECRET_ACCESS_KEY=synthetic-secret
DUPLICATI_PASSPHRASE=synthetic-passphrase
export AWS_ENDPOINT_URL=   https://aws.example   
ENV
for operation in backup verify; do
	: >"$test_root/env.json"
	TEST_ENV_OUT="$test_root/env.json" run_unit 100 "$operation"
	dest=$(jq -r '.[1]' "$test_root/calls")
	[[ $dest == *"&s3-server-name=aws.example" ]] || fail "$operation omitted s3-server-name=aws.example: $dest"
	jq -e '.AWS_ENDPOINT_URL == "https://aws.example"' "$test_root/env.json" >/dev/null ||
		fail "$operation did not trim exported AWS_ENDPOINT_URL: $(cat "$test_root/env.json")"
done
cat >"$test_root/credentials" <<ENV
AWS_ACCESS_KEY_ID=synthetic-key
AWS_SECRET_ACCESS_KEY=synthetic-secret
DUPLICATI_PASSPHRASE=synthetic-passphrase
ENV
for operation in backup verify; do
	: >"$test_root/env.json"
	TEST_AWS_ENDPOINT_URL=$'\thttps://aws.example   ' TEST_ENV_OUT="$test_root/env.json" run_unit 100 "$operation"
	dest=$(jq -r '.[1]' "$test_root/calls")
	[[ $dest == *"&s3-server-name=aws.example" ]] || fail "$operation omitted s3-server-name=aws.example: $dest"
	jq -e '.AWS_ENDPOINT_URL == "https://aws.example"' "$test_root/env.json" >/dev/null ||
		fail "$operation did not trim inherited AWS_ENDPOINT_URL: $(cat "$test_root/env.json")"
done
# Whitespace-only R2_S3_ENDPOINT_URL falls back instead of exporting an empty endpoint.
for fallback in \
	'R2_ACCOUNT_ID=test-account|test-account.r2.cloudflarestorage.com|https://test-account.r2.cloudflarestorage.com' \
	'R2_S3_ENDPOINT=host.example|host.example|https://host.example' \
	'R2_S3_ENDPOINT=  host.example  |host.example|https://host.example' \
	'R2_ACCOUNT_ID=test-account  |test-account.r2.cloudflarestorage.com|https://test-account.r2.cloudflarestorage.com' \
	'export AWS_ENDPOINT_URL=   https://aws.example   |aws.example|https://aws.example'; do
	IFS='|' read -r fallback_line expected_host expected_endpoint <<<"$fallback"
	cat >"$test_root/credentials" <<ENV
AWS_ACCESS_KEY_ID=synthetic-key
AWS_SECRET_ACCESS_KEY=synthetic-secret
DUPLICATI_PASSPHRASE=synthetic-passphrase
R2_S3_ENDPOINT=   
R2_S3_ENDPOINT_URL=   
$fallback_line
ENV
	for operation in backup verify; do
		: >"$test_root/env.json"
		TEST_ENV_OUT="$test_root/env.json" run_unit 100 "$operation"
		dest=$(jq -r '.[1]' "$test_root/calls")
		[[ $dest == *"&s3-server-name=$expected_host" ]] || fail "$operation omitted fallback s3-server-name=$expected_host: $dest"
		jq -e --arg ep "$expected_endpoint" '.AWS_ENDPOINT_URL == $ep' "$test_root/env.json" >/dev/null ||
			fail "$operation did not fall back on blank R2_S3_ENDPOINT_URL: $(cat "$test_root/env.json")"
	done
done
for bad_endpoint in \
	'' \
	'R2_S3_ENDPOINT_URL=https://' \
	'R2_S3_ENDPOINT_URL=https:///onlypath' \
	'R2_S3_ENDPOINT_URL=https://?foo=bar' \
	'R2_S3_ENDPOINT_URL=https://#frag' \
	'R2_S3_ENDPOINT_URL=https:/url.example' \
	'R2_S3_ENDPOINT_URL=http:/url.example' \
	'R2_S3_ENDPOINT_URL=://url.example' \
	'R2_S3_ENDPOINT_URL=ftp://url.example/path' \
	'R2_S3_ENDPOINT_URL=ftp:url.example' \
	'R2_S3_ENDPOINT_URL=https://user:pass@url.example/path' \
	'R2_S3_ENDPOINT_URL=https://url.example:' \
	'R2_S3_ENDPOINT_URL=https://url.example&s3-client=aws' \
	'R2_S3_ENDPOINT_URL=   '; do
	cat >"$test_root/credentials" <<ENV
AWS_ACCESS_KEY_ID=synthetic-key
AWS_SECRET_ACCESS_KEY=synthetic-secret
DUPLICATI_PASSPHRASE=synthetic-passphrase
$bad_endpoint
ENV
	for operation in backup verify; do
		run_unit 1 "$operation"
		grep -Fq 'R2 endpoint missing' "$test_root/output" || fail "$operation did not report missing endpoint"
		[[ ! -s $test_root/calls ]] || fail "$operation called duplicati-cli without an endpoint"
	done
done
mv "$test_root/credentials.good" "$test_root/credentials"
printf 'PASS URL-only endpoints resolve and missing endpoints fail closed\n'
