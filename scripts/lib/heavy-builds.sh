# shellcheck shell=bash
# Sourced by build.sh. Not executable on its own.
#
# Nix limits how many builds run, not how much memory they use, so several heavy
# compiles at once can exhaust it. heavy_builds_first builds those one by one.

# heavy_builds_planned < DRY_RUN_OUTPUT
#
# Prints the derivations that `nix build --dry-run` lists as built locally.
heavy_builds_planned() {
	awk '
		/^(these [0-9]+ derivations|this derivation) will be built:$/ { listed = 1; next }
		listed && /^  \/nix\/store\/.*\.drv$/ { print $1; next }
		{ listed = 0 }
	'
}

# heavy_builds_select PATTERN_FILE < DERIVATION_JSON
#
# Prints one "DRV|INPUT^OUTPUTS INPUT^OUTPUTS" line per heavy derivation. The
# inputs are the planned ones that are not heavy themselves.
heavy_builds_select() {
	jq -r --rawfile patterns "$1" '
		def abs: if startswith("/") then . else "/nix/store/" + . end;
		def words: if type == "string" then split(" ") else . // [] end;
		($patterns | split("\n") | map(select(test("^\\s*(#|$)") | not))) as $patterns
		| .derivations as $planned
		| def heavy:
			.name as $name
			| (any(.outputs[]; has("hash")) | not)
			and (
				((.env.requiredSystemFeatures | words) + (.structuredAttrs.requiredSystemFeatures | words)
					| index("big-parallel") != null)
				or any($patterns[]; . as $pattern | $name | test($pattern))
			);
		$planned
		| to_entries[]
		| select(.value | heavy)
		| [
			(.key | abs),
			([.value.inputs.drvs | to_entries[]
				| select($planned[.key] != null and ($planned[.key] | heavy | not))
				| (.key | abs) + "^" + (.value.outputs | join(","))] | join(" "))
		] | join("|")
	'
}

# heavy_builds_order < SELECT_OUTPUT
#
# Puts each derivation after the ones it depends on: a dependency always has the
# smaller closure.
heavy_builds_order() {
	local line requisites
	while IFS= read -r line; do
		requisites="$(nix-store --query --requisites "${line%%|*}")" || return
		printf '%s\t%s\n' "$(wc -l <<<"${requisites}")" "${line}"
	done | sort -n | cut -f2-
}

# heavy_builds_first INSTALLABLE PATTERN_FILE ROOTS_DIR NIX_FLAG...
#
# Builds the heavy derivations INSTALLABLE needs, each after its light inputs.
# The links in ROOTS_DIR keep the results from garbage collection until the
# caller has deployed. With --keep-going, a failure skips only the derivations
# that need the failed one, and the function still fails at the end: the caller's
# parallel build would otherwise retry every failed one at once.
heavy_builds_first() {
	local installable="$1" patterns="$2" roots="$3"
	shift 3

	local dry_run
	if ! dry_run="$(nix build --dry-run --no-link "${installable}" "$@" 2>&1)"; then
		printf '%s\n' "${dry_run}" >&2
		return 1
	fi

	local planned
	planned="$(heavy_builds_planned <<<"${dry_run}")"
	if [[ -z ${planned} ]]; then
		if [[ ${dry_run} == *"will be built"* ]]; then
			printf 'heavy-builds: cannot read the build list from nix build --dry-run\n' >&2
			return 1
		fi
		return 0
	fi

	local derivations selected ordered
	derivations="$(nix derivation show --stdin <<<"${planned}")" || return
	selected="$(heavy_builds_select "${patterns}" <<<"${derivations}")" || return
	[[ -n ${selected} ]] || return 0
	ordered="$(heavy_builds_order <<<"${selected}")" || return

	local keep_going=false flag
	for flag in "$@"; do
		[[ ${flag} != "--keep-going" ]] || keep_going=true
	done

	local -a heavy light
	mapfile -t heavy <<<"${ordered}"
	mkdir -p "${roots}" || return

	local index drv name requisites blocker
	local -a failed=()
	for index in "${!heavy[@]}"; do
		drv="${heavy[index]%%|*}"
		name="${drv##*/}"
		name="${name%.drv}"
		read -ra light <<<"${heavy[index]#*|}"
		if ((${#failed[@]} > 0)); then
			requisites="$(nix-store --query --requisites "${drv}")" || return
			if blocker="$(grep -m1 -xF -f <(printf '%s\n' "${failed[@]}") <<<"${requisites}")"; then
				printf 'heavy-builds: skipping %s: it needs %s, which failed\n' "${name}" "${blocker##*/}" >&2
				continue
			fi
		fi
		printf '==> Heavy build %s/%s: %s\n' "$((index + 1))" "${#heavy[@]}" "${name#*-}"
		if ! heavy_builds_one "${drv}" "${roots}/${name}" "${#light[@]}" "${light[@]}" "$@"; then
			[[ ${keep_going} == "true" ]] || return 1
			printf 'heavy-builds: %s failed; continuing\n' "${name}" >&2
			failed+=("${drv}")
		fi
	done
	if ((${#failed[@]} > 0)); then
		printf 'heavy-builds: %s heavy build(s) failed\n' "${#failed[@]}" >&2
		return 1
	fi
}

# heavy_builds_one DRV LINK LIGHT_COUNT LIGHT... NIX_FLAG...
heavy_builds_one() {
	local drv="$1" link="$2" count="$3"
	shift 3
	if ((count > 0)); then
		nix build --no-link "${@:1:count}" "${@:count+1}" || return
	fi
	nix build --out-link "${link}" "${drv}^*" "${@:count+1}" --max-jobs 1
}
