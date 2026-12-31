# shellcheck shell=bash
# _wrapper.nix sets defaultConfigDir, defaultHome, tmpDir, coreutils, findBin, mergePython,
# mergeScript, nssWrapperLib, controlledBash, cacheWarning and codexBin, and in front of
# them exports the variables of _env.nix and extraEnv. cacheWarning is empty without the
# browser cache.
# shellcheck disable=SC2154
cfgDir="${CODEX_HOME:-$defaultConfigDir}"
export CODEX_HOME="$cfgDir"
base="$cfgDir/config.base.toml"
nixProjects="$cfgDir/projects.nix.toml"
userProjects="$cfgDir/trusted-projects.toml"
userOverrides="$cfgDir/overrides.toml"
out="$cfgDir/config.toml"
nssDir="$cfgDir/runtime/nss"
passwdFile="$nssDir/passwd"
groupFile="$nssDir/group"
tmpOut=""
tmpPasswd=""
tmpGroup=""

mkdir -p "$cfgDir"
mkdir -p "$tmpDir" || {
	echo "codex-wrapper: ERROR: failed to create scratch directory at $tmpDir" >&2
	exit 1
}
export TMPDIR="$tmpDir"

# Temp files a SIGKILLed launch left behind; the age bound spares a concurrent launch's.
for staleDir in "$cfgDir" "$nssDir"; do
	[ -d "$staleDir" ] || continue
	"$findBin" "$staleDir" -maxdepth 1 -type f \
		\( -name 'codex-config.????????.toml' -o -name 'trusted-projects.toml.????????' \
		-o -name 'passwd.????????' -o -name 'group.????????' \) \
		-mmin +1 -delete ||
		echo "codex-wrapper: WARNING: failed to remove stale temp files in $staleDir" >&2
done

cleanupMergeArtifacts() {
	if [ -n "$tmpOut" ] && [ -e "$tmpOut" ]; then
		"$coreutils/rm" -f -- "$tmpOut"
	fi
}

cleanupNssArtifacts() {
	if [ -n "$tmpPasswd" ] && [ -e "$tmpPasswd" ]; then
		"$coreutils/rm" -f -- "$tmpPasswd"
	fi
	if [ -n "$tmpGroup" ] && [ -e "$tmpGroup" ]; then
		"$coreutils/rm" -f -- "$tmpGroup"
	fi
}

hashInputs() {
	for path in "$mergeScript" "$base" "$nixProjects" "$userProjects" "$userOverrides"; do
		if [ -f "$path" ]; then
			printf 'file\t%s\t' "$path"
			"$coreutils/sha256sum" "$path"
		else
			printf 'missing\t%s\n' "$path"
		fi
	done | "$coreutils/sha256sum" | awk '{print $1}'
}

prepareBashShellOverride() {
	uid="$("$coreutils/id" -u)" || {
		echo "codex-wrapper: ERROR: failed to resolve current uid" >&2
		exit 1
	}
	gid="$("$coreutils/id" -g)" || {
		echo "codex-wrapper: ERROR: failed to resolve current gid" >&2
		exit 1
	}
	user="$("$coreutils/id" -un 2>/dev/null)" || user="user"
	group="$("$coreutils/id" -gn 2>/dev/null)" || group="group"

	mkdir -p "$nssDir" || {
		echo "codex-wrapper: ERROR: failed to create NSS runtime dir at $nssDir" >&2
		exit 1
	}
	tmpPasswd="$("$coreutils/mktemp" "$nssDir/passwd.XXXXXXXX")" || {
		echo "codex-wrapper: ERROR: failed to create temp NSS passwd file in $nssDir" >&2
		exit 1
	}
	trap cleanupNssArtifacts EXIT INT TERM
	tmpGroup="$("$coreutils/mktemp" "$nssDir/group.XXXXXXXX")" || {
		echo "codex-wrapper: ERROR: failed to create temp NSS group file in $nssDir" >&2
		exit 1
	}
	printf '%s:x:%s:%s::%s:%s\n' \
		"$user" \
		"$uid" \
		"$gid" \
		"${HOME:-$defaultHome}" \
		"$controlledBash" >"$tmpPasswd" || {
			echo "codex-wrapper: ERROR: failed to write NSS passwd override at $tmpPasswd" >&2
			exit 1
		}
	printf '%s:x:%s:\n' "$group" "$gid" >"$tmpGroup" || {
		echo "codex-wrapper: ERROR: failed to write NSS group override at $tmpGroup" >&2
		exit 1
	}
	"$coreutils/mv" -f -- "$tmpGroup" "$groupFile" || {
		echo "codex-wrapper: ERROR: failed to install NSS group override at $groupFile" >&2
		exit 1
	}
	tmpGroup=""
	"$coreutils/mv" -f -- "$tmpPasswd" "$passwdFile" || {
		echo "codex-wrapper: ERROR: failed to install NSS passwd override at $passwdFile" >&2
		exit 1
	}
	tmpPasswd=""
	trap - EXIT INT TERM

	export CODEX_ORIGINAL_LD_PRELOAD="${LD_PRELOAD-}"
	export LD_PRELOAD="$nssWrapperLib${LD_PRELOAD:+:$LD_PRELOAD}"
	export NSS_WRAPPER_PASSWD="$passwdFile"
	export NSS_WRAPPER_GROUP="$groupFile"
}

if [ -f "$base" ]; then
	inputHash="$(hashInputs)"
	cachedHash=""
	if [ -s "$out" ]; then
		cachedHash="$(awk '/^# codex-wrapper inputs: / {print $4}' "$out")" || cachedHash=""
	fi

	if [ ! -s "$out" ] || [ "$cachedHash" != "$inputHash" ]; then
		tmpOut="$("$coreutils/mktemp" "$cfgDir/codex-config.XXXXXXXX.toml")" || {
			echo "codex-wrapper: ERROR: failed to create temporary config file in $cfgDir" >&2
			exit 1
		}
		trap cleanupMergeArtifacts EXIT INT TERM

		# Saving trust can change an input, so hash the inputs again before merging them.
		if "$mergePython" "$mergeScript" "$base" --save-trust &&
			inputHash="$(hashInputs)" &&
			"$mergePython" "$mergeScript" "$base" "$inputHash" >"$tmpOut"; then
			if [ -s "$tmpOut" ]; then
				"$coreutils/mv" -f -- "$tmpOut" "$out" || {
					echo "codex-wrapper: ERROR: failed to install merged config at $out" >&2
					exit 1
				}
				tmpOut=""
				trap - EXIT INT TERM
			else
				echo "codex-wrapper: ERROR: merged config is empty or missing at $tmpOut" >&2
				exit 1
			fi
		else
			mergeStatus=$?
			echo "codex-wrapper: ERROR: failed to merge config (exit $mergeStatus)" >&2
			echo "codex-wrapper: ERROR: base=$base nixProjects=$nixProjects userProjects=$userProjects userOverrides=$userOverrides out=$out" >&2
			exit "$mergeStatus"
		fi
	fi
fi

prepareBashShellOverride
if [ -n "$cacheWarning" ]; then
	# Only consume the activation notice at a terminal, never on a protocol stream.
	pending="$cfgDir/runtime/browser-cache-warning"
	if [[ -t 0 && -t 2 && -d "$pending" && "${CODEX_INTERNAL_ORIGINATOR_OVERRIDE-}" != "Codex Desktop" ]]; then
		echo "$cacheWarning" >&2
		"$coreutils/rmdir" -- "$pending" || echo "codex-wrapper: could not clear $pending" >&2
	fi
fi
exec "$codexBin" --no-daemon "$@"
