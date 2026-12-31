# shellcheck shell=bash
# Part of the Home Manager activation script, which defines run and uses set -eu.
# home.nix sets the variables that are not assigned here.
# shellcheck disable=SC1090,SC2154
renderedDir="$(dirname "$renderedConfig")"
protondriveFingerprintFile="$renderedDir/protondrive-credentials.fingerprint"

run mkdir -p "$renderedDir"
chmod 700 "$renderedDir"
tmpConfig="$(mktemp "$renderedDir/rclone.conf.XXXXXX")"
trap 'rm -f "$tmpConfig"' EXIT

{
	printf '[r2]\n'
	printf 'type = s3\n'
	printf 'provider = Cloudflare\n'
	printf 'env_auth = true\n'
	if [ -n "$endpointFile" ]; then
		if [ -r "$endpointFile" ]; then
			printf 'endpoint = %s\n' "$(cat "$endpointFile")"
		else
			# Home Manager also runs at boot, before the login that renders
			# this file, so keep the endpoint from the last activation.
			echo "rclone r2 endpoint file is missing or unreadable at $endpointFile; keeping the previous endpoint, if any" >&2
			if [ -r "$renderedConfig" ]; then
				sed -n '/^\[r2\]$/,/^\[/{ /^endpoint *=/p; }' "$renderedConfig"
			fi
		fi
	fi
} >"$tmpConfig"

if [ "$gdriveEnabled" = true ]; then
	# The sops secret may not be materialized yet on a first
	# activation; skip with a warning instead of aborting the
	# whole home-manager activation under set -eu.
	if [ ! -r "$gdriveEnvPath" ]; then
		echo "rclone gdrive env file is missing or unreadable at $gdriveEnvPath; skipping gdrive remote refresh for this activation" >&2
		# Carry the previously rendered [gdrive] stanza forward so a
		# transiently unreadable secret does not drop a working
		# remote from the rewritten config.
		if [ -r "$renderedConfig" ]; then
			prevGdrive="$(sed -n '/^\[gdrive\]$/,/^\[/{ /^\[gdrive\]$/p; /^\[/!p; }' "$renderedConfig")"
			if [ -n "$prevGdrive" ]; then
				printf '\n%s\n' "$prevGdrive" >>"$tmpConfig"
				echo "rclone gdrive remote preserved from the previous rendered config" >&2
			fi
		fi
	else
		unset GDRIVE_CLIENT_ID GDRIVE_CLIENT_SECRET GDRIVE_TOKEN
		. "$gdriveEnvPath"

		if [ -z "${GDRIVE_CLIENT_ID:-}" ] || [ -z "${GDRIVE_CLIENT_SECRET:-}" ]; then
			echo "rclone gdrive env file is missing GDRIVE_CLIENT_ID or GDRIVE_CLIENT_SECRET: $gdriveEnvPath" >&2
			exit 1
		fi

		{
			printf '\n[gdrive]\n'
			printf 'type = drive\n'
			printf 'client_id = %s\n' "$GDRIVE_CLIENT_ID"
			printf 'client_secret = %s\n' "$GDRIVE_CLIENT_SECRET"
			printf 'scope = drive\n'
			# The file is read as shell code, which drops the double quotes
			# of a JSON value that is not wrapped in single quotes.
			case "${GDRIVE_TOKEN:-}" in
			"") ;;
			*'"access_token"'*) printf 'token = %s\n' "$GDRIVE_TOKEN" ;;
			*) echo "rclone gdrive token in $gdriveEnvPath is not valid JSON; wrap the value of GDRIVE_TOKEN in single quotes" >&2 ;;
			esac
		} >>"$tmpConfig"
	fi
fi

if [ "$protondriveEnabled" = true ]; then
	protondriveCredentialsState=unavailable
	protondriveCredentialMaterial=""
	unset PROTONDRIVE_USERNAME PROTONDRIVE_PASSWORD PROTONDRIVE_OTP_SECRET_KEY PROTONDRIVE_MAILBOX_PASSWORD

	if [ "$protondriveAuthSource" = onePassword ]; then
		protondriveLookupFailed=0
		protondriveUsernameRaw=""
		protondrivePasswordRaw=""
		protondriveOtpUri=""
		protondriveOtpSeed=""
		protondriveMailboxPasswordRaw=""
		# A locked desktop app raises an unlock/biometric prompt and
		# blocks op read until it is answered; time out instead of
		# stalling activation, and let the existing failure path
		# below take the warn-and-preserve branch.
		#
		# Each read is gated on the running total because the first
		# expiry already proves the vault will not answer: unguarded,
		# the remaining three re-raise the same prompt and wait it out
		# again, so a locked vault cost 4 x 30s of every switch on
		# every host carrying the op:// source, which is the delay the
		# timeout was added to bound.
		protondriveUsernameRaw="$(timeout 30 "$opExecutable" read --no-newline "$protondriveUsernameRef")" || protondriveLookupFailed=1
		if [ "$protondriveLookupFailed" -eq 0 ]; then
			protondrivePasswordRaw="$(timeout 30 "$opExecutable" read --no-newline "$protondrivePasswordRef")" || protondriveLookupFailed=1
		fi
		# otp_secret_key and mailbox_password are per-account optional
		# (2FA / two-password accounts only), so an empty configured
		# ref opts out instead of being read.
		if [ "$protondriveLookupFailed" -eq 0 ] && [ -n "$protondriveOtpRef" ]; then
			protondriveOtpUri="$(timeout 30 "$opExecutable" read --no-newline "$protondriveOtpRef")" || protondriveLookupFailed=1
		fi
		if [ "$protondriveLookupFailed" -eq 0 ] && [ -n "$protondriveMailboxPasswordRef" ]; then
			protondriveMailboxPasswordRaw="$(timeout 30 "$opExecutable" read --no-newline "$protondriveMailboxPasswordRef")" || protondriveLookupFailed=1
		fi

		if [ "$protondriveLookupFailed" -eq 0 ]; then
			if [ -n "$protondriveOtpRef" ]; then
				case "$protondriveOtpUri" in
				otpauth://*)
					protondriveOtpSeed="$(printf '%s\n' "$protondriveOtpUri" | sed -n 's/.*[?&]secret=\([^&]*\).*/\1/p')"
					;;
				*)
					# 1Password stores the one-time password field
					# verbatim, which is commonly the bare base32 seed
					# rather than an otpauth:// URI.
					protondriveOtpSeed="$protondriveOtpUri"
					;;
				esac
				# Validate whichever arm produced it: an otpauth:// URI
				# built with ?attribute=otp carries a rendered code in
				# secret= just as a bare field can hold one. Digits 2-7 are
				# base32, so a code passes a bare character test and the
				# length floor is what separates the two (RFC 4226 R6 puts
				# the shared secret at 128 bits, and no TOTP seed is under
				# the 16 characters of an 80-bit one).
				protondriveOtpSeed="$(printf '%s' "$protondriveOtpSeed" | tr -d ' ' | sed -n '/^[A-Za-z2-7]\{16,\}=*$/p')"
				if [ -z "$protondriveOtpSeed" ]; then
					echo "rclone protondrive 1Password OTP reference did not yield a base32 TOTP seed of at least 16 characters, from either an otpauth:// secret= parameter or a bare field value; it must hold the stable seed, not the rendered six-digit code" >&2
					protondriveCredentialsState=invalid
				fi
			fi

			if [ -z "$protondriveUsernameRaw" ] || [ -z "$protondrivePasswordRaw" ]; then
				echo "rclone protondrive 1Password references returned an empty username or password" >&2
				protondriveCredentialsState=invalid
			fi

			# A configured ref that reads back empty is a configuration
			# error, not an opt-out: opting out is an empty ref, which
			# never reaches op read. Rendering the stanza without
			# mailbox_password instead would authenticate and then fail
			# to decrypt, which is the silent outcome the OTP arm above
			# already treats as fatal.
			if [ -n "$protondriveMailboxPasswordRef" ] && [ -z "$protondriveMailboxPasswordRaw" ]; then
				echo "rclone protondrive 1Password mailbox-password reference returned an empty value; clear mailboxPasswordRef to opt out of a two-password account instead of pointing it at a blank field" >&2
				protondriveCredentialsState=invalid
			fi

			if [ "$protondriveCredentialsState" != invalid ]; then
				PROTONDRIVE_USERNAME="$protondriveUsernameRaw"
				PROTONDRIVE_PASSWORD="$(printf '%s\n' "$protondrivePasswordRaw" | "$rcloneExecutable" obscure -)" || protondriveCredentialsState=invalid
				if [ -n "$protondriveOtpSeed" ]; then
					PROTONDRIVE_OTP_SECRET_KEY="$(printf '%s\n' "$protondriveOtpSeed" | "$rcloneExecutable" obscure -)" || protondriveCredentialsState=invalid
				fi
				if [ -n "$protondriveMailboxPasswordRaw" ]; then
					PROTONDRIVE_MAILBOX_PASSWORD="$(printf '%s\n' "$protondriveMailboxPasswordRaw" | "$rcloneExecutable" obscure -)" || protondriveCredentialsState=invalid
				fi
				# rclone obscure draws a fresh random IV per call, so the
				# ciphertexts above differ on every activation. Fingerprint
				# the stable 1Password values instead.
				protondriveCredentialMaterial="$(printf '%s\n%s\n%s\n%s' "$protondriveUsernameRaw" "$protondrivePasswordRaw" "$protondriveOtpSeed" "$protondriveMailboxPasswordRaw")"
				if [ "$protondriveCredentialsState" != invalid ]; then
					protondriveCredentialsState=ready
				fi
			fi
		fi

		if [ "$protondriveLookupFailed" -ne 0 ]; then
			echo "rclone protondrive 1Password credentials are unavailable; skipping protondrive remote refresh for this activation" >&2
		fi
	else
		# The SOPS secret may be unmaterialized on a first activation,
		# so preserve a working remote instead of aborting activation.
		if [ ! -r "$protondriveEnvPath" ]; then
			echo "rclone protondrive env file is missing or unreadable at $protondriveEnvPath; skipping protondrive remote refresh for this activation" >&2
		else
			. "$protondriveEnvPath"

			if [ -z "${PROTONDRIVE_USERNAME:-}" ] || [ -z "${PROTONDRIVE_PASSWORD:-}" ]; then
				echo "rclone protondrive env file is missing PROTONDRIVE_USERNAME or PROTONDRIVE_PASSWORD: $protondriveEnvPath" >&2
				protondriveCredentialsState=invalid
			else
				# Already obscured in the secret, so these are stable.
				protondriveCredentialMaterial="$(printf '%s\n%s\n%s\n%s' "$PROTONDRIVE_USERNAME" "$PROTONDRIVE_PASSWORD" "${PROTONDRIVE_OTP_SECRET_KEY:-}" "${PROTONDRIVE_MAILBOX_PASSWORD:-}")"
				protondriveCredentialsState=ready
			fi
		fi
	fi

	if [ "$protondriveCredentialsState" = invalid ]; then
		exit 1
	elif [ "$protondriveCredentialsState" = ready ]; then
		# The protondrive backend persists reusable login credentials
		# in the remote stanza after authentication. Preserve only
		# those backend-owned keys when every login credential is
		# unchanged; dropping them forces a fresh Proton login, and
		# Proton rate-limits repeated logins.
		prevProtonSession=""
		protondriveFingerprint="$(printf '%s' "$protondriveCredentialMaterial" | sha256sum | cut -d' ' -f1)"
		if
			[ -r "$protondriveFingerprintFile" ] && [ -r "$renderedConfig" ] &&
				[ "$(cat "$protondriveFingerprintFile")" = "$protondriveFingerprint" ]
		then
			prevProtonSession="$(sed -n '/^\[protondrive\]$/,/^\[/{ /^client_uid *=/p; /^client_access_token *=/p; /^client_refresh_token *=/p; /^client_salted_key_pass *=/p; }' "$renderedConfig")"
		fi

		# password/otp_secret_key/mailbox_password are rclone-obscured;
		# the backend reveals them. enable_caching is forced off because
		# Proton's change-event system is unimplemented.
		{
			printf '\n[protondrive]\n'
			printf 'type = protondrive\n'
			printf 'username = %s\n' "$PROTONDRIVE_USERNAME"
			printf 'password = %s\n' "$PROTONDRIVE_PASSWORD"
			if [ -n "${PROTONDRIVE_OTP_SECRET_KEY:-}" ]; then
				printf 'otp_secret_key = %s\n' "$PROTONDRIVE_OTP_SECRET_KEY"
			fi
			if [ -n "${PROTONDRIVE_MAILBOX_PASSWORD:-}" ]; then
				printf 'mailbox_password = %s\n' "$PROTONDRIVE_MAILBOX_PASSWORD"
			fi
			if [ -n "$prevProtonSession" ]; then
				printf '%s\n' "$prevProtonSession"
			fi
			printf 'enable_caching = false\n'
		} >>"$tmpConfig"
	else
		# Carry the previous stanza forward when 1Password is locked or
		# a SOPS secret is unavailable during a transient activation.
		if [ -r "$renderedConfig" ]; then
			prevProton="$(sed -n '/^\[protondrive\]$/,/^\[/{ /^\[protondrive\]$/p; /^\[/!p; }' "$renderedConfig")"
			if [ -n "$prevProton" ]; then
				printf '\n%s\n' "$prevProton" >>"$tmpConfig"
				echo "rclone protondrive remote preserved from the previous rendered config" >&2
			fi
		fi
	fi

	unset PROTONDRIVE_USERNAME PROTONDRIVE_PASSWORD PROTONDRIVE_OTP_SECRET_KEY PROTONDRIVE_MAILBOX_PASSWORD
	unset protondriveUsernameRaw protondrivePasswordRaw protondriveOtpUri protondriveOtpSeed protondriveMailboxPasswordRaw
	unset prevProtonSession protondriveCredentialMaterial
fi

chmod 600 "$tmpConfig"
run mv "$tmpConfig" "$renderedConfig"

if [ -n "${protondriveFingerprint:-}" ]; then
	# A digest of the credentials, not the credentials: the config
	# beside it already carries their reversible obscured form.
	# Moved through run like the config above: a dry run that wrote
	# this while leaving the config alone would leave the digest
	# describing credentials the stanza beside it never received, and
	# the next real activation would read that as "unchanged" and
	# graft the pre-rotation session keys onto the new stanza.
	tmpFingerprint="$(mktemp "$renderedDir/protondrive-credentials.fingerprint.XXXXXX")"
	trap 'rm -f "$tmpConfig" "$tmpFingerprint"' EXIT
	printf '%s\n' "$protondriveFingerprint" >"$tmpFingerprint"
	chmod 600 "$tmpFingerprint"
	run mv "$tmpFingerprint" "$protondriveFingerprintFile"
fi
