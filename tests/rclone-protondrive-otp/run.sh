# shellcheck shell=bash
# protondrive-otp-check.nix sets the paths, the seed and the activation scripts.
# The activation scripts are only known at run time, and they call run.
# shellcheck disable=SC1090,SC2129,SC2154,SC2329
set -o errexit -o nounset -o pipefail

# Every path here is fixed at eval time, so without the sandbox's
# private /tmp another user could plant the root and have the
# activation script's mkdir and writes follow its symlinks. mkdir
# fails on an existing directory or symlink, which also catches
# leftover state from an earlier unsandboxed run.
if ! mkdir -m 700 -- "$check_root" 2>/dev/null; then
	echo "apps/rclone-protondrive-otp: $check_root already exists; this check needs the sandbox's private /tmp" >&2
	exit 1
fi
trap 'rm -rf -- "$check_root"' EXIT

export HOME="$check_root/home"
mkdir -p "$HOME"

# writeShellApplication lints the sync script, but an activation
# entry is a raw string that nothing lints, which is how this branch
# grew to its current size unchecked. SC1090 is excluded because
# both env files it names are resolved at run time by design.
shellcheck --shell=bash --severity=warning --exclude=SC1090 \
	"$activation" "$mailbox_activation" \
	"$sops_activation" "$no_otp_activation"

fail() {
	echo "apps/rclone-protondrive-otp: $1" >&2
	exit 1
}

# Runs an activation entry as Home Manager does, with errexit on and a run
# that executes or, for a dry run, prints. Nothing here may use || or if on
# the subshell: Bash would then ignore errexit inside it.
activate() {
	local entry=$1 prefix=${2:-}
	set +e
	(
		set -e
		run() {
			if [ -n "$prefix" ]; then echo "$prefix $*"; else "$@"; fi
		}
		. "$entry"
	) >"$check_root/stdout" 2>"$check_root/stderr"
	rc=$?
	set -e
	printf '%s' "$rc"
}

run_activation_keeping_config() {
	activate "$activation"
}

run_activation() {
	rm -rf -- "$check_root/config"
	run_activation_keeping_config
}

# Home Manager's run echoes instead of executing under --dry-run,
# so anything the entry writes outside run survives a dry run.
run_dry_activation() {
	activate "$activation" DRY:
}

run_no_otp_activation() {
	rm -rf -- "$check_root/config"
	activate "$no_otp_activation"
}

run_mailbox_activation() {
	rm -rf -- "$check_root/config"
	activate "$mailbox_activation"
}

run_sops_activation_keeping_config() {
	activate "$sops_activation"
}

run_sops_activation() {
	rm -rf -- "$check_root/config"
	run_sops_activation_keeping_config
}

# sops stores these already obscured, which is why this arm never
# calls rclone and why its fingerprint material is the ciphertext
# rather than the plaintext the op:// arm digests.
write_sops_env() {
	printf 'PROTONDRIVE_USERNAME=%s\n' user@proton.me >"$sops_env"
	printf 'PROTONDRIVE_PASSWORD=%s\n' "$1" >>"$sops_env"
	printf 'PROTONDRIVE_OTP_SECRET_KEY=%s\n' stored-otp >>"$sops_env"
	printf 'PROTONDRIVE_MAILBOX_PASSWORD=%s\n' stored-mailbox >>"$sops_env"
}

# A seed pasted verbatim into the 1Password field, which is what op
# read returns when the operator did not store an otpauth:// URI.
rc=$(OP_STUB_OTP="$seed" run_activation)
[ "$rc" -eq 0 ] || fail "a bare base32 seed must not fail activation (exit $rc)"
grep -qxF "otp_secret_key = obscured:$seed" "$rendered" ||
	fail "a bare base32 seed must render otp_secret_key"

# 1Password renders the field as this URI when the operator stored a
# full otpauth:// value; the seed must come back identical.
rc=$(OP_STUB_OTP="otpauth://totp/Proton:me?secret=$seed&issuer=Proton" run_activation)
[ "$rc" -eq 0 ] || fail "an otpauth:// URI must not fail activation (exit $rc)"
grep -qxF "otp_secret_key = obscured:$seed" "$rendered" ||
	fail "an otpauth:// URI must render the same otp_secret_key as its bare seed"

# 1Password groups the printed seed for legibility; op read returns
# the spacing verbatim.
rc=$(OP_STUB_OTP="MFRG GZDF MZTW Q2LK NNWG 23TP OBYX E43U" run_activation)
[ "$rc" -eq 0 ] || fail "a space-grouped seed must not fail activation (exit $rc)"
grep -qxF "otp_secret_key = obscured:$seed" "$rendered" ||
	fail "a space-grouped seed must render the same otp_secret_key"

# ?attribute=otp renders the current code instead of the seed.
# Digits 2-7 are base32, so a code can satisfy a bare character-class
# test on length alone; obscuring one yields a remote that cannot
# authenticate and never says why.
for code in 234567 123456 23456723; do
	rc=$(OP_STUB_OTP="$code" run_activation)
	[ "$rc" -ne 0 ] || fail "the rendered six-digit code $code must fail activation"
	grep -q 'OTP reference did not yield' "$check_root/stderr" ||
		fail "the rendered code $code must be rejected by the OTP diagnostic"
done

# A literal secret= outside the query string once matched the case
# guard while failing the extraction, which left the seed empty,
# kept the state at ready, and rendered a stanza with no
# otp_secret_key rather than failing.
rc=$(OP_STUB_OTP="otpauth://totp/xsecret=y" run_activation)
[ "$rc" -ne 0 ] || fail "an otpauth:// URI whose secret= is not a query parameter must fail activation"
[ ! -e "$rendered" ] ||
	! grep -q '^\[protondrive\]$' "$rendered" ||
	fail "a rejected OTP value must not render a [protondrive] stanza"

rc=$(OP_STUB_OTP="otpauth://totp/Proton:me?issuer=Proton" run_activation)
[ "$rc" -ne 0 ] || fail "an otpauth:// URI with no secret= must fail activation"

rc=$(OP_STUB_OTP="" run_activation)
[ "$rc" -ne 0 ] || fail "an empty OTP value must fail activation while otpRef is set"

# The lookup-failure branch gates whether the OTP parsing runs at
# all, so it decides whether a locked vault reads as a transient
# skip or as the configuration error that exits 1. Seed a good
# config first, then lock the vault without clearing it.
rc=$(OP_STUB_OTP="$seed" run_activation)
[ "$rc" -eq 0 ] || fail "seeding the preserve path must succeed (exit $rc)"
# A locked vault answers no read, so the first expiry settles the
# outcome. Unguarded, the other three re-raise the same prompt and
# wait out another timeout each, adding 90 seconds to every switch.
: >"$check_root/op-calls"
rc=$(OP_STUB_CALLS="$check_root/op-calls" OP_STUB_FAIL=1 run_activation_keeping_config)
[ "$rc" -eq 0 ] || fail "an unavailable 1Password must not fail activation (exit $rc)"
[ "$(wc -l <"$check_root/op-calls")" -eq 1 ] ||
	fail "a failing op read must short-circuit the remaining reads"
grep -qxF "otp_secret_key = obscured:$seed" "$rendered" ||
	fail "an unavailable 1Password must carry the previous stanza forward"
grep -q 'credentials are unavailable' "$check_root/stderr" ||
	fail "an unavailable 1Password must warn"
# The seed was never read, so reporting it as malformed would turn a
# transient lock into a failed switch.
! grep -q 'OTP reference did not yield' "$check_root/stderr" ||
	fail "an unavailable 1Password must not report an OTP validation failure"

rc=$(OP_STUB_FAIL=1 run_activation)
[ "$rc" -eq 0 ] ||
	fail "an unavailable 1Password with nothing to preserve must not fail activation (exit $rc)"
! grep -q '^\[protondrive\]$' "$rendered" ||
	fail "an unavailable 1Password with nothing to preserve must not render a stanza"

# The backend writes these into the stanza after a login, and Proton
# rate-limits repeated logins, so they must survive an activation
# that changed nothing. obscure draws a random IV per call, which is
# why the rendered ciphertext cannot be the comparison and a
# fingerprint of the 1Password values stands in for it.
rc=$(OP_STUB_OTP="$seed" run_activation)
[ "$rc" -eq 0 ] || fail "seeding the session-preservation path must succeed (exit $rc)"
printf 'client_uid = uid-1\nclient_access_token = tok-1\n' >>"$rendered"

rc=$(OP_STUB_OTP="$seed" run_activation_keeping_config)
[ "$rc" -eq 0 ] || fail "an unchanged credential set must not fail activation (exit $rc)"
grep -qxF 'client_uid = uid-1' "$rendered" ||
	fail "an unchanged credential set must preserve the session keys"
grep -qxF 'client_access_token = tok-1' "$rendered" ||
	fail "an unchanged credential set must preserve every session key"

rc=$(OP_STUB_OTP="$seed" OP_STUB_PASSWORD=rotated run_activation_keeping_config)
[ "$rc" -eq 0 ] || fail "a rotated password must not fail activation (exit $rc)"
! grep -q '^client_uid = ' "$rendered" ||
	fail "a rotated password must drop the session keys"

# ?attribute=otp renders the code into the URI's own secret=, so
# validating only the bare arm would let the same six digits through
# by the other shape.
rc=$(OP_STUB_OTP="otpauth://totp/Proton:me?secret=234567&issuer=Proton" run_activation)
[ "$rc" -ne 0 ] || fail "an otpauth:// URI carrying a rendered code must fail activation"
rc=$(OP_STUB_OTP="otpauth://totp/Proton:me?secret=MFRG%3D&issuer=Proton" run_activation)
[ "$rc" -ne 0 ] || fail "an otpauth:// URI whose secret= is not decodable base32 must fail activation"

# An account with no 2FA. The empty ref skips the read, the
# validation and the obscure, so the stanza must come out
# well-formed with no otp_secret_key rather than failing the way a
# configured ref reading back empty does.
rc=$(OP_STUB_OTP="should-not-be-read" run_no_otp_activation)
[ "$rc" -eq 0 ] || fail "an empty otpRef must not fail activation (exit $rc)"
grep -q '^\[protondrive\]$' "$rendered" ||
	fail "an empty otpRef must still render a [protondrive] stanza"
! grep -q '^otp_secret_key' "$rendered" ||
	fail "an empty otpRef must render no otp_secret_key"
grep -qxF 'password = obscured:proton-password' "$rendered" ||
	fail "an empty otpRef must still render the password"
! grep -q 'OTP reference did not yield' "$check_root/stderr" ||
	fail "an empty otpRef must not report an OTP validation failure"

# A configured mailboxPasswordRef that reads back blank would
# otherwise render a stanza that authenticates and then cannot
# decrypt. Opting out is an empty ref, which never reaches op read.
rc=$(OP_STUB_OTP="$seed" OP_STUB_MAILBOX=mailbox-secret run_mailbox_activation)
[ "$rc" -eq 0 ] || fail "a populated mailbox reference must not fail activation (exit $rc)"
grep -qxF 'mailbox_password = obscured:mailbox-secret' "$rendered" ||
	fail "a populated mailbox reference must render mailbox_password"

rc=$(OP_STUB_OTP="$seed" OP_STUB_MAILBOX="" run_mailbox_activation)
[ "$rc" -ne 0 ] || fail "a blank mailbox reference must fail activation"
# The exit 1 precedes the run mv, so the config is absent rather
# than stanza-free; grep on a missing path would satisfy this by
# exiting 2, which is not the same assertion.
[ ! -e "$rendered" ] ||
	! grep -q '^\[protondrive\]$' "$rendered" ||
	fail "a blank mailbox reference must not render a stanza"

# A dry run must not advance the fingerprint while leaving the
# config it describes untouched: the next real activation would read
# that as an unchanged credential set and graft the pre-rotation
# session keys onto the post-rotation stanza.
fingerprint="$check_root/config/rclone/protondrive-credentials.fingerprint"
rc=$(OP_STUB_OTP="$seed" run_activation)
[ "$rc" -eq 0 ] || fail "seeding the dry-run path must succeed (exit $rc)"
before=$(cat "$fingerprint")
config_before=$(cat "$rendered")

rc=$(OP_STUB_OTP="$seed" OP_STUB_PASSWORD=rotated run_dry_activation)
[ "$rc" -eq 0 ] || fail "a dry run must not fail activation (exit $rc)"
[ "$(cat "$fingerprint")" = "$before" ] ||
	fail "a dry run must not advance the credential fingerprint"
[ "$(cat "$rendered")" = "$config_before" ] ||
	fail "a dry run must not rewrite the rendered config"
[ -z "$(find "$check_root/config/rclone" -name 'protondrive-credentials.fingerprint.*' -print -quit)" ] ||
	fail "a dry run must not leave a staged fingerprint behind"

# The sops arm reaches the same fingerprint comparison through its
# own credential-material assembly, which nothing executed: a defect
# confined to it grafts pre-rotation session keys onto a
# post-rotation stanza with every assertion above still green.
write_sops_env already-obscured-1
rc=$(run_sops_activation)
[ "$rc" -eq 0 ] || fail "a materialized sops secret must not fail activation (exit $rc)"
# Verbatim, not "obscured:...": the secret already holds the
# obscured form, so this arm must not re-obscure it.
grep -qxF 'password = already-obscured-1' "$rendered" ||
	fail "the sops source must render the secret's obscured password verbatim"
grep -qxF 'otp_secret_key = stored-otp' "$rendered" ||
	fail "the sops source must render otp_secret_key"
grep -qxF 'mailbox_password = stored-mailbox' "$rendered" ||
	fail "the sops source must render mailbox_password"

printf 'client_uid = uid-1\nclient_access_token = tok-1\n' >>"$rendered"
rc=$(run_sops_activation_keeping_config)
[ "$rc" -eq 0 ] || fail "an unchanged sops secret must not fail activation (exit $rc)"
grep -qxF 'client_uid = uid-1' "$rendered" ||
	fail "an unchanged sops secret must preserve the session keys"
grep -qxF 'client_access_token = tok-1' "$rendered" ||
	fail "an unchanged sops secret must preserve every session key"

write_sops_env already-obscured-2
rc=$(run_sops_activation_keeping_config)
[ "$rc" -eq 0 ] || fail "a rotated sops password must not fail activation (exit $rc)"
! grep -q '^client_uid = ' "$rendered" ||
	fail "a rotated sops password must drop the session keys"

# sops-nix materializes the secret after the switch, so an absent
# one is the first-activation case, not a configuration error.
# Removed rather than chmod 000, because the builder can be uid 0.
printf 'client_uid = uid-2\n' >>"$rendered"
rm -f -- "$sops_env"
rc=$(run_sops_activation_keeping_config)
[ "$rc" -eq 0 ] || fail "an unmaterialized sops secret must not fail activation (exit $rc)"
grep -q 'env file is missing or unreadable' "$check_root/stderr" ||
	fail "an unmaterialized sops secret must warn"
grep -qxF 'client_uid = uid-2' "$rendered" ||
	fail "an unmaterialized sops secret must carry the previous stanza forward"

# A secret that materialized without the login pair is a
# configuration error, and takes the same exit 1 the op:// arm does.
printf 'PROTONDRIVE_USERNAME=%s\n' user@proton.me >"$sops_env"
rc=$(run_sops_activation)
[ "$rc" -ne 0 ] || fail "a sops secret with no PROTONDRIVE_PASSWORD must fail activation"
[ ! -e "$rendered" ] ||
	! grep -q '^\[protondrive\]$' "$rendered" ||
	fail "a rejected sops secret must not render a [protondrive] stanza"

# The endpoint file and the Google Drive secret come from the user's own
# secrets, so these runs only point the entry at files made here.
remotes_activation="$check_root/remotes.sh"
endpoint="$check_root/endpoint"
gdrive_env="$check_root/gdrive-env"
sed -e "s|^endpointFile=.*|endpointFile=$endpoint|" \
	-e "s|^gdriveEnabled=.*|gdriveEnabled=true|" \
	-e "s|^gdriveEnvPath=.*|gdriveEnvPath=$gdrive_env|" \
	-e "s|^protondriveEnabled=.*|protondriveEnabled=false|" \
	"$activation" >"$remotes_activation"
write_gdrive_env() {
	printf 'GDRIVE_CLIENT_ID=id\nGDRIVE_CLIENT_SECRET=secret\nGDRIVE_TOKEN=%s\n' "$1" >"$gdrive_env"
}
token='{"access_token":"a","token_type":"Bearer"}'

rm -rf -- "$check_root/config"
write_gdrive_env "'$token'"
rc=$(activate "$remotes_activation")
[ "$rc" -eq 0 ] || fail "a missing endpoint file must not fail activation (exit $rc)"
! grep -q '^endpoint' "$rendered" || fail "no endpoint can be known on the first activation"
grep -qxF "token = $token" "$rendered" || fail "a quoted gdrive token must be rendered unchanged"

# Home Manager runs at boot without the login that renders the endpoint file.
echo https://account.example >"$endpoint"
rc=$(activate "$remotes_activation")
[ "$rc" -eq 0 ] || fail "a readable endpoint file must not fail activation (exit $rc)"
rm -f -- "$endpoint"
for run in first second; do
	rc=$(activate "$remotes_activation")
	[ "$rc" -eq 0 ] || fail "a $run boot must not fail activation (exit $rc)"
	[ "$(grep -cxF 'endpoint = https://account.example' "$rendered")" -eq 1 ] ||
		fail "a $run boot must keep the r2 endpoint"
	grep -q 'keeping the previous endpoint' "$check_root/stderr" || fail "a $run boot must warn"
done

write_gdrive_env "$token"
rc=$(activate "$remotes_activation")
[ "$rc" -eq 0 ] || fail "an unquoted gdrive token must not fail activation (exit $rc)"
! grep -q '^token' "$rendered" || fail "a gdrive token that lost its quotes must not be rendered"
grep -q 'wrap the value of GDRIVE_TOKEN in single quotes' "$check_root/stderr" ||
	fail "an unquoted gdrive token must be reported"

touch "$out"
