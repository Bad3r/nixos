# shellcheck shell=bash
# Stand-in for the 1Password CLI. The variables OP_STUB_* set its answers.
if [ "${1:-}" != read ]; then
	echo "op stub: expected 'read', got: $*" >&2
	exit 1
fi
# Counted so the check can assert that a failing read short-circuits
# the remaining three rather than waiting out four timeouts.
if [ -n "${OP_STUB_CALLS-}" ]; then
	printf '%s\n' "$*" >>"$OP_STUB_CALLS"
fi
# A locked desktop app, and equally the exit 124 of the timeout the
# script wraps each read in.
if [ -n "${OP_STUB_FAIL-}" ]; then
	echo "op stub: vault is locked" >&2
	exit 1
fi
ref="${3:-}"
case "${ref##*/}" in
username) printf '%s' "${OP_STUB_USERNAME-user@proton.me}" ;;
password) printf '%s' "${OP_STUB_PASSWORD-proton-password}" ;;
"one-time password") printf '%s' "${OP_STUB_OTP-}" ;;
mailbox) printf '%s' "${OP_STUB_MAILBOX-}" ;;
*)
	echo "op stub: unknown reference: $ref" >&2
	exit 1
	;;
esac
