#!/usr/bin/env bash
# shellcheck shell=bash
# Exercises scripts/cache-coverage.sh against stubbed nix and curl binaries so
# the derivation-graph walk, stock comparison, seven-way classification,
# allowlist, inconclusive fail-closed gate, and thresholds run without network
# access or flake evaluation.
set -euo pipefail
export LC_ALL=C
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
unset ALLOW_DIRTY ALLOW_SECRET_COPY

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="${SCRIPT_DIR}/../../scripts/cache-coverage.sh"

if [[ ! -x ${SUT} ]]; then
	printf 'classification.sh: SUT not executable at %s\n' "${SUT}" >&2
	exit 2
fi

TMP_SANDBOX="$(mktemp -d)"
trap 'rm -rf "${TMP_SANDBOX}"' EXIT
FIXTURE_SHELL="$(command -v bash)"

BIN_DIR="${TMP_SANDBOX}/bin"
mkdir -p "${BIN_DIR}"

cat >"${BIN_DIR}/nix" <<EOF_NIX
#!${FIXTURE_SHELL}
EOF_NIX
cat >>"${BIN_DIR}/nix" <<'EOF_NIX'
set -euo pipefail
if [[ ${1:-} == "--extra-experimental-features" ]]; then
	shift 2
fi
cmd="${1:-}"
shift || true
case "${cmd}" in
path-info)
	if [[ -f ${CACHE_COV_FIXTURE}/toplevel.drv ]]; then
		cat "${CACHE_COV_FIXTURE}/toplevel.drv"
	else
		printf 'stub nix: evaluation failed\n' >&2
		exit 1
	fi
	;;
derivation)
	sub="${1:-}"
	shift || true
	[[ ${sub} == "show" ]] || {
		printf 'stub nix: unexpected derivation subcommand: %s\n' "${sub}" >&2
		exit 64
	}
	for drv in "$@"; do
		printf '%s\n' "${drv}" >>"${CACHE_COV_FIXTURE}/walked.log"
	done
	jq -n --slurpfile all "${CACHE_COV_FIXTURE}/derivations.json" \
		--args '{derivations: ($all[0] | with_entries(select(.key as $k | $ARGS.positional | index($k)))
			| with_entries(.key |= split("/")[-1]
			  | .value.inputs.drvs |= with_entries(.key |= split("/")[-1]
			    | .value |= {outputs: ., dynamicOutputs: {}})))}' \
		"$@"
	;;
eval)
	all_args=" $* "
	if [[ ${all_args} == *" --expr "* ]]; then
		while [[ $# -gt 0 && $1 != --expr ]]; do shift; done
		[[ $# -eq 2 && $1 == --expr ]]
		# Evaluate the candidate lookup against local attributes. The injected
		# import ignores the pinned source, so fetchTree is never forced.
		nix-instantiate --store dummy:// --eval --strict --json \
			--argstr fixture "$(<"${CACHE_COV_FIXTURE}/stock.json")" \
			--expr "{ fixture }: (import: ($2)) (_: _: builtins.mapAttrs
		      (_: v: { outPath = v.p; version = v.v; name = v.m; })
		      (builtins.fromJSON fixture))"
	elif [[ ${all_args} == *"nix.settings"* ]]; then
		while [[ $# -gt 0 && $1 != --apply ]]; do shift; done
		[[ $# -eq 2 && $1 == --apply ]]
		settings="$(<"${CACHE_COV_FIXTURE}/substituters.json")"
		nix-instantiate --store dummy:// --eval --strict --json --expr "($2) (builtins.fromJSON ''${settings}'')"
	elif [[ ${all_args} == *"nixosConfigurations"* ]]; then
		cat "${CACHE_COV_FIXTURE}/hosts.json"
	else
		printf 'stub nix: unexpected eval args: %s\n' "${all_args}" >&2
		exit 64
	fi
	;;
*)
	printf 'stub nix: unexpected command: %s\n' "${cmd}" >&2
	exit 64
	;;
esac
EOF_NIX
chmod +x "${BIN_DIR}/nix"

cat >"${BIN_DIR}/curl" <<EOF_CURL
#!${FIXTURE_SHELL}
EOF_CURL
cat >>"${BIN_DIR}/curl" <<'EOF_CURL'
set -euo pipefail
config_file=""
out_file=""
last_arg=""
while [[ $# -gt 0 ]]; do
	case "$1" in
	--config)
		config_file="$2"
		shift 2
		;;
	--output)
		out_file="$2"
		shift 2
		;;
	--parallel-max | --max-time | --retry | --write-out)
		shift 2
		;;
	--parallel | --silent)
		shift
		;;
	*)
		last_arg="$1"
		shift
		;;
	esac
done

lookup_tsv() {
	local file="$1" key="$2" default="$3"
	if [[ -f ${file} ]]; then
		awk -F '\t' -v k="${key}" '$1 == k { print $2; found = 1; exit } END { if (!found) print "'"${default}"'" }' "${file}"
	else
		printf '%s\n' "${default}"
	fi
}

if [[ -n ${config_file} ]]; then
	while IFS= read -r line; do
		[[ ${line} == url\ =\ \"* ]] || continue
		url="${line#url = \"}"
		url="${url%\"}"
		code="$(lookup_tsv "${CACHE_COV_FIXTURE}/probe-codes.tsv" "${url}" "404")"
		if [[ ${code} == "OMIT" ]]; then
			continue
		fi
		printf '%s %s\n' "${code}" "${url}"
	done <"${config_file}"
elif [[ -n ${out_file} ]]; then
	size="$(lookup_tsv "${CACHE_COV_FIXTURE}/narsizes.tsv" "${last_arg}" "")"
	if [[ -n ${size} ]]; then
		printf 'NarSize: %s\n' "${size}" >"${out_file}"
	else
		: >"${out_file}"
	fi
else
	printf 'stub curl: expected --config or --output\n' >&2
	exit 64
fi
EOF_CURL
chmod +x "${BIN_DIR}/curl"

export PATH="${BIN_DIR}:${PATH}"

tests_passed=0
tests_ran=()

pass() {
	tests_passed=$((tests_passed + 1))
	tests_ran+=("${FUNCNAME[1]}")
}

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}

init_repo() {
	local dir="$1"
	mkdir -p "${dir}/modules" "${dir}/scripts"
	git -C "${dir}" init -q -b main
	git -C "${dir}" config user.email test@example.invalid
	git -C "${dir}" config user.name "Test User"
	printf '%s\n' '{}' >"${dir}/flake.nix"
	cat >"${dir}/flake.lock" <<'EOF_LOCK'
{
  "nodes": {
    "root": {
      "inputs": {
        "nixpkgs": "nixpkgs"
      }
    },
    "nixpkgs": {
      "locked": {
        "type": "github",
        "owner": "Bad3r",
        "repo": "nixpkgs",
        "rev": "0123456789abcdef0123456789abcdef01234567",
        "narHash": "sha256-test"
      }
    }
  }
}
EOF_LOCK
	printf '%s\n' '# example module mentioning unfree-pkg' >"${dir}/modules/example.nix"
	cat >"${dir}/scripts/cache-coverage-allowlist.txt" <<'EOF_ALLOW'
# Accepted divergences

gtksourceview-* # GTK4 source view override
EOF_ALLOW
	git -C "${dir}" add flake.nix flake.lock modules/example.nix scripts/cache-coverage-allowlist.txt
	git -C "${dir}" commit -q -m "initial fixture"
}

new_fixture() {
	local name="$1"
	CACHE_COV_FIXTURE="${TMP_SANDBOX}/fix-${name}"
	export CACHE_COV_FIXTURE
	rm -rf "${CACHE_COV_FIXTURE}"
	mkdir -p "${CACHE_COV_FIXTURE}"
	printf '["testhost"]\n' >"${CACHE_COV_FIXTURE}/hosts.json"
	printf '{"substituters":["https://cache.nixos.org"],"extra-substituters":[]}\n' >"${CACHE_COV_FIXTURE}/substituters.json"
	printf '{}\n' >"${CACHE_COV_FIXTURE}/stock.json"
	: >"${CACHE_COV_FIXTURE}/probe-codes.tsv"
	: >"${CACHE_COV_FIXTURE}/narsizes.tsv"
	: >"${CACHE_COV_FIXTURE}/walked.log"
}

run_sut() {
	local out="$1" err="$2"
	shift 2
	sut_rc=0
	"${SUT}" "$@" >"${out}" 2>"${err}" || sut_rc=$?
}

assert_rc() {
	local label="$1" want="$2" err_file="$3"
	if [[ ${sut_rc} -ne ${want} ]]; then
		printf 'stderr:\n' >&2
		cat "${err_file}" >&2 || true
		fail "${label}: expected exit ${want}, got ${sut_rc}"
	fi
}

assert_group_contains() {
	local group="$1" file="$2" pkg="$3"
	awk -v group="${group}" -v pkg="${pkg}" '
	    /^  [^ ]/ { current = $1 }
	    /^    [^ ]/ && current == group && $1 == pkg { found = 1 }
	    END { exit !found }
	' "${file}" || fail "expected ${pkg} under ${group}"
}

assert_contains() {
	local label="$1" file="$2" needle="$3"
	if ! grep -qF -- "${needle}" "${file}"; then
		printf -- '--- %s ---\n' "${file}" >&2
		cat "${file}" >&2 || true
		fail "${label}: expected output to contain: ${needle}"
	fi
}

assert_not_contains() {
	local label="$1" file="$2" needle="$3"
	if grep -qF -- "${needle}" "${file}"; then
		printf -- '--- %s ---\n' "${file}" >&2
		cat "${file}" >&2 || true
		fail "${label}: expected output not to contain: ${needle}"
	fi
}

test_cli_validation_and_lock_errors() {
	local repo="${TMP_SANDBOX}/repo-cli"
	local out="${TMP_SANDBOX}/cli.out" err="${TMP_SANDBOX}/cli.err"
	init_repo "${repo}"
	new_fixture cli

	run_sut "${out}" "${err}" --help
	assert_rc "--help" 0 "${err}"
	assert_contains "--help" "${out}" "Usage:"

	run_sut "${out}" "${err}" --flake-dir "${repo}" --max-count 010
	assert_rc "octal --max-count" 2 "${err}"
	assert_contains "octal --max-count" "${err}" "non-negative decimal integer"

	run_sut "${out}" "${err}" --flake-dir "${repo}" --max-count -1
	assert_rc "negative --max-count" 2 "${err}"

	run_sut "${out}" "${err}" --flake-dir "${repo}" --max-size not-a-size
	assert_rc "bad --max-size" 2 "${err}"
	assert_contains "bad --max-size" "${err}" "cannot parse --max-size"

	run_sut "${out}" "${err}" --bogus
	assert_rc "unknown flag" 2 "${err}"
	assert_contains "unknown flag" "${err}" "unknown option: --bogus"

	local no_nix="${TMP_SANDBOX}/repo-no-nix"
	mkdir -p "${no_nix}"
	run_sut "${out}" "${err}" --flake-dir "${no_nix}"
	assert_rc "missing flake.nix" 2 "${err}"
	assert_contains "missing flake.nix" "${err}" "flake.nix not found"

	local no_lock="${TMP_SANDBOX}/repo-no-lock"
	mkdir -p "${no_lock}"
	: >"${no_lock}/flake.nix"
	run_sut "${out}" "${err}" --flake-dir "${no_lock}"
	assert_rc "missing flake.lock" 2 "${err}"
	assert_contains "missing flake.lock" "${err}" "flake.lock not found"

	local bad_type="${TMP_SANDBOX}/repo-bad-type"
	init_repo "${bad_type}"
	cat >"${bad_type}/flake.lock" <<'EOF_LOCK'
{
  "nodes": {
    "root": { "inputs": { "nixpkgs": "nixpkgs" } },
    "nixpkgs": { "locked": { "type": "path", "path": "/tmp/x" } }
  }
}
EOF_LOCK
	run_sut "${out}" "${err}" --flake-dir "${bad_type}" --host testhost
	assert_rc "non-github nixpkgs" 2 "${err}"
	assert_contains "non-github nixpkgs" "${err}" "unsupported nixpkgs input type"

	local follows="${TMP_SANDBOX}/repo-follows"
	init_repo "${follows}"
	cat >"${follows}/flake.lock" <<'EOF_LOCK'
{
  "nodes": {
    "root": { "inputs": { "nixpkgs": ["other", "nixpkgs"] } }
  }
}
EOF_LOCK
	run_sut "${out}" "${err}" --flake-dir "${follows}" --host testhost
	assert_rc "follows nixpkgs" 2 "${err}"
	assert_contains "follows nixpkgs" "${err}" "follows path"

	pass
}

test_all_substitutable_stops_walk() {
	local repo="${TMP_SANDBOX}/repo-served"
	local out="${TMP_SANDBOX}/served.out" err="${TMP_SANDBOX}/served.err"
	init_repo "${repo}"
	new_fixture served

	local top="/nix/store/00000000000000000000000000000000-nixos-system-testhost.drv"
	local child="/nix/store/11111111111111111111111111111111-child.drv"
	printf '%s\n' "${top}" >"${CACHE_COV_FIXTURE}/toplevel.drv"
	cat >"${CACHE_COV_FIXTURE}/derivations.json" <<EOF_DRV
{
  "${top}": {
    "name": "nixos-system-testhost",
    "system": "x86_64-linux",
    "outputs": { "out": { "path": "00000000000000000000000000000000-nixos-system-testhost" } },
    "inputs": { "drvs": { "${child}": ["out"] } }
  },
  "${child}": {
    "name": "child-1.0",
    "system": "x86_64-linux",
    "outputs": { "out": { "path": "11111111111111111111111111111111-child-1.0" } },
    "inputs": { "drvs": {} }
  }
}
EOF_DRV
	printf 'https://cache.nixos.org/00000000000000000000000000000000.narinfo\t200\n' \
		>"${CACHE_COV_FIXTURE}/probe-codes.tsv"

	run_sut "${out}" "${err}" --flake-dir "${repo}" --host testhost
	assert_rc "all substitutable" 0 "${err}"
	assert_contains "all substitutable" "${out}" "summary: testhost OK (everything substitutable)"
	assert_not_contains "walk stopped at served toplevel" "${CACHE_COV_FIXTURE}/walked.log" "${child}"

	pass
}

test_multi_output_partial_serve_descends() {
	local repo="${TMP_SANDBOX}/repo-multi"
	local out="${TMP_SANDBOX}/multi.out" err="${TMP_SANDBOX}/multi.err"
	init_repo "${repo}"
	new_fixture multi

	local top="/nix/store/00000000000000000000000000000000-top.drv"
	local multi="/nix/store/22222222222222222222222222222222-multi-1.0.drv"
	local grand="/nix/store/33333333333333333333333333333333-grandchild.drv"
	printf '%s\n' "${top}" >"${CACHE_COV_FIXTURE}/toplevel.drv"
	cat >"${CACHE_COV_FIXTURE}/derivations.json" <<EOF_DRV
{
  "${top}": {
    "name": "top",
    "system": "x86_64-linux",
    "outputs": { "out": { "path": "00000000000000000000000000000000-top" } },
    "inputs": { "drvs": { "${multi}": ["out"] } }
  },
  "${multi}": {
    "name": "multi-1.0",
    "system": "x86_64-linux",
    "outputs": {
      "out": { "path": "22222222222222222222222222222222-multi-1.0" },
      "doc": { "path": "22222222222222222222222222222223-multi-1.0-doc" }
    },
    "inputs": { "drvs": { "${grand}": ["out"] } }
  },
  "${grand}": {
    "name": "grandchild",
    "system": "x86_64-linux",
    "outputs": { "out": { "path": "33333333333333333333333333333333-grandchild" } },
    "inputs": { "drvs": {} }
  }
}
EOF_DRV
	printf 'https://cache.nixos.org/22222222222222222222222222222222.narinfo\t200\n' \
		>"${CACHE_COV_FIXTURE}/probe-codes.tsv"

	run_sut "${out}" "${err}" --flake-dir "${repo}" --host testhost
	assert_rc "partial multi-output" 0 "${err}"
	assert_contains "descended past partial multi-output" "${CACHE_COV_FIXTURE}/walked.log" "${grand}"
	assert_group_contains "local-only" "${out}" "multi-1.0"

	pass
}

test_seven_way_classification_and_extra_substituters() {
	local repo="${TMP_SANDBOX}/repo-classes"
	local out="${TMP_SANDBOX}/classes.out" err="${TMP_SANDBOX}/classes.err"
	init_repo "${repo}"
	new_fixture classes

	local top="/nix/store/00000000000000000000000000000000-nixos-system-testhost.drv"
	local unfree="/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-unfree-pkg-2.0.drv"
	local gtk="/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-gtksourceview-4.8.4.drv"
	local div="/nix/store/cccccccccccccccccccccccccccccccc-diverged-pkg-1.0.drv"
	local lag="/nix/store/dddddddddddddddddddddddddddddddd-hydra-lag-1.0.drv"
	local fod="/nix/store/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee-source-tarball.drv"
	local i686="/nix/store/ffffffffffffffffffffffffffffffff-foreign-i686-1.0.drv"
	local dbus="/nix/store/99999999999999999999999999999999-dbus-1.drv"

	printf '%s\n' "${top}" >"${CACHE_COV_FIXTURE}/toplevel.drv"
	printf '{"substituters":["https://cache.nixos.org"],"extra-substituters":["https://nixpkgs-unfree.cachix.org?priority=50"]}\n' \
		>"${CACHE_COV_FIXTURE}/substituters.json"

	cat >"${CACHE_COV_FIXTURE}/derivations.json" <<EOF_DRV
{
  "${top}": {
    "name": "nixos-system-testhost",
    "system": "x86_64-linux",
    "outputs": { "out": { "path": "00000000000000000000000000000000-nixos-system-testhost" } },
    "inputs": {
      "drvs": {
        "${unfree}": ["out"],
        "${gtk}": ["out"],
        "${div}": ["out"],
        "${lag}": ["out"],
        "${fod}": ["out"],
        "${i686}": ["out"],
        "${dbus}": ["out"]
      }
    }
  },
  "${unfree}": {
    "name": "unfree-pkg-2.0",
    "env": { "pname": "unfree-pkg", "version": "2.0" },
    "system": "x86_64-linux",
    "outputs": { "out": { "path": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-unfree-pkg-2.0" } },
    "inputs": { "drvs": {} }
  },
  "${gtk}": {
    "name": "gtksourceview-4.8.4",
    "env": { "pname": "gtksourceview", "version": "4.8.4" },
    "system": "x86_64-linux",
    "outputs": { "out": { "path": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-gtksourceview-4.8.4" } },
    "inputs": { "drvs": {} }
  },
  "${div}": {
    "name": "diverged-pkg-1.0",
    "env": { "pname": "diverged-pkg", "version": "1.0" },
    "system": "x86_64-linux",
    "outputs": { "out": { "path": "cccccccccccccccccccccccccccccccc-diverged-pkg-1.0" } },
    "inputs": { "drvs": {} }
  },
  "${lag}": {
    "name": "hydra-lag-1.0",
    "env": { "pname": "hydra-lag", "version": "1.0" },
    "system": "x86_64-linux",
    "outputs": {
      "doc": { "path": "dddddddddddddddddddddddddddddddd-hydra-lag-1.0-doc" },
      "out": { "path": "ddddddddddddddddddddddddddddddde-hydra-lag-1.0" }
    },
    "inputs": { "drvs": {} }
  },
  "${fod}": {
    "name": "source-tarball",
    "env": { "out": "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee-source-tarball" },
    "system": "x86_64-linux",
    "outputs": { "out": { "hash": "sha256-abc" } },
    "inputs": { "drvs": {} }
  },
  "${i686}": {
    "name": "foreign-i686-1.0",
    "env": { "pname": "foreign-i686", "version": "1.0" },
    "system": "i686-linux",
    "outputs": { "out": { "path": "ffffffffffffffffffffffffffffffff-foreign-i686-1.0" } },
    "inputs": { "drvs": {} }
  },
  "${dbus}": {
    "name": "dbus-1",
    "system": "x86_64-linux",
    "outputs": { "out": { "path": "99999999999999999999999999999999-dbus-1" } },
    "inputs": { "drvs": {} }
  }
}
EOF_DRV

	cat >"${CACHE_COV_FIXTURE}/stock.json" <<'EOF_STOCK'
{
  "unfree-pkg": { "p": "/nix/store/uuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuu-unfree-pkg-2.0", "v": "2.0", "m": "unfree-pkg-2.0" },
  "gtksourceview4": { "p": "/nix/store/gggggggggggggggggggggggggggggggg-gtksourceview-4.8.4", "v": "4.8.4", "m": "gtksourceview-4.8.4" },
  "diverged-pkg": { "p": "/nix/store/vvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvv-diverged-pkg-1.0", "v": "1.0", "m": "diverged-pkg-1.0" },
  "hydra-lag": { "p": "/nix/store/ddddddddddddddddddddddddddddddde-hydra-lag-1.0", "v": "1.0", "m": "hydra-lag-1.0" },
  "foreign-i686": { "p": "/nix/store/wwwwwwwwwwwwwwwwwwwwwwwwwwwwwwww-foreign-i686-1.0", "v": "1.0", "m": "foreign-i686-1.0" },
  "dbus": { "p": "/nix/store/xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx-dbus-1.14.10", "v": "1.14.10", "m": "dbus-1.14.10" }
}
EOF_STOCK

	cat >"${CACHE_COV_FIXTURE}/probe-codes.tsv" <<'EOF_PROBES'
https://nixpkgs-unfree.cachix.org/uuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuu.narinfo	200
https://cache.nixos.org/gggggggggggggggggggggggggggggggg.narinfo	200
https://cache.nixos.org/wwwwwwwwwwwwwwwwwwwwwwwwwwwwwwww.narinfo	200
EOF_PROBES
	printf 'https://nixpkgs-unfree.cachix.org/uuuuuuuuuuuuuuuuuuuuuuuuuuuuuuuu.narinfo\t2048\n' \
		>"${CACHE_COV_FIXTURE}/narsizes.tsv"

	run_sut "${out}" "${err}" --flake-dir "${repo}" --host testhost
	assert_rc "default threshold fails" 1 "${err}"
	assert_contains "unexpected-local count" "${out}" "unexpected-local (1)"
	assert_group_contains "unexpected-local" "${out}" "unfree-pkg-2.0"
	assert_contains "unexpected-local hint" "${out}" "hint: modules/example.nix"
	assert_contains "unexpected-local base" "${out}" "https://nixpkgs-unfree.cachix.org 200"
	assert_contains "allowlisted count" "${out}" "allowlisted (1)"
	assert_group_contains "allowlisted" "${out}" "gtksourceview-4.8.4"
	assert_contains "diverged-uncached count" "${out}" "diverged-uncached (1)"
	assert_group_contains "diverged-uncached" "${out}" "diverged-pkg-1.0"
	assert_contains "inconclusive count" "${out}" "inconclusive (0)"
	assert_contains "uncached-stock count" "${out}" "uncached-stock (1)"
	assert_group_contains "uncached-stock" "${out}" "hydra-lag-1.0"
	assert_contains "fetch count" "${out}" "fetch (1)"
	assert_group_contains "fetch" "${out}" "source-tarball"
	assert_contains "local-only count" "${out}" "local-only (3)"
	assert_group_contains "local-only" "${out}" "foreign-i686-1.0"
	assert_group_contains "local-only" "${out}" "dbus-1"
	assert_contains "result line" "${out}" "result: FAIL (1 unexpected-local, stock nar 2.0K;"

	run_sut "${out}" "${err}" --flake-dir "${repo}" --host testhost --max-count 0 --max-size 4K
	assert_rc "over --max-count only" 1 "${err}"

	run_sut "${out}" "${err}" --flake-dir "${repo}" --host testhost --max-count 1 --max-size 4K
	assert_rc "within thresholds" 0 "${err}"
	assert_contains "ok result line" "${out}" "result: OK (1 unexpected-local)"

	run_sut "${out}" "${err}" --flake-dir "${repo}" --host testhost --max-count 1 --max-size 1K
	assert_rc "over --max-size" 1 "${err}"
	assert_contains "over size result line" "${out}" "result: FAIL (1 unexpected-local"

	printf '["alpha","beta"]\n' >"${CACHE_COV_FIXTURE}/hosts.json"
	run_sut "${out}" "${err}" --flake-dir "${repo}" --max-count 1 --max-size 8K
	assert_rc "both hosts over --max-count" 1 "${err}"
	assert_contains "first host" "${out}" "alpha"
	assert_contains "second host" "${out}" "beta"
	assert_contains "total of both hosts" "${out}" "result: FAIL (2 unexpected-local, stock nar 4.0K;"

	rm "${CACHE_COV_FIXTURE}/toplevel.drv"
	run_sut "${out}" "${err}" --flake-dir "${repo}"
	assert_rc "failed evaluation" 2 "${err}"
	assert_contains "failed evaluation" "${err}" "evaluation failed for alpha"

	pass
}

test_inconclusive_stock_probe_fails_closed() {
	local repo="${TMP_SANDBOX}/repo-inc"
	local out="${TMP_SANDBOX}/inc.out" err="${TMP_SANDBOX}/inc.err"
	init_repo "${repo}"
	new_fixture inc

	local top="/nix/store/00000000000000000000000000000000-top.drv"
	local pkg="/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-flaky-1.0.drv"
	printf '%s\n' "${top}" >"${CACHE_COV_FIXTURE}/toplevel.drv"
	printf '{"substituters":["https://cache.nixos.org"],"extra-substituters":["https://extra.cache.invalid"]}\n' \
		>"${CACHE_COV_FIXTURE}/substituters.json"
	cat >"${CACHE_COV_FIXTURE}/derivations.json" <<EOF_DRV
{
  "${top}": {
    "name": "top",
    "system": "x86_64-linux",
    "outputs": { "out": { "path": "00000000000000000000000000000000-top" } },
    "inputs": { "drvs": { "${pkg}": ["out"] } }
  },
  "${pkg}": {
    "name": "flaky-1.0",
    "env": { "pname": "flaky", "version": "1.0" },
    "system": "x86_64-linux",
    "outputs": { "out": { "path": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-flaky-1.0" } },
    "inputs": { "drvs": {} }
  }
}
EOF_DRV
	printf '{"flaky":{"p":"/nix/store/ssssssssssssssssssssssssssssssss-flaky-1.0","v":"1.0","m":"flaky-1.0"}}\n' \
		>"${CACHE_COV_FIXTURE}/stock.json"
	printf 'https://extra.cache.invalid/ssssssssssssssssssssssssssssssss.narinfo\t429\n' \
		>"${CACHE_COV_FIXTURE}/probe-codes.tsv"

	run_sut "${out}" "${err}" --flake-dir "${repo}" --host testhost
	assert_rc "429 stock probe" 2 "${err}"
	assert_contains "inconclusive group" "${out}" "inconclusive (1)"
	assert_contains "inconclusive reason" "${out}" "http 429"
	assert_contains "inconclusive stderr" "${err}" "stock-path probes could not be resolved"

	printf 'https://extra.cache.invalid/ssssssssssssssssssssssssssssssss.narinfo\tOMIT\n' \
		>"${CACHE_COV_FIXTURE}/probe-codes.tsv"
	run_sut "${out}" "${err}" --flake-dir "${repo}" --host testhost
	assert_rc "omitted stock probe" 2 "${err}"
	assert_contains "000 warning" "${err}" "narinfo probes returned no HTTP code"
	assert_contains "000 inconclusive" "${out}" "http 000"

	pass
}

test_missing_host_system_fails_closed() {
	local repo="${TMP_SANDBOX}/repo-nosys"
	local out="${TMP_SANDBOX}/nosys.out" err="${TMP_SANDBOX}/nosys.err"
	init_repo "${repo}"
	new_fixture nosys

	local top="/nix/store/00000000000000000000000000000000-top.drv"
	printf '%s\n' "${top}" >"${CACHE_COV_FIXTURE}/toplevel.drv"
	cat >"${CACHE_COV_FIXTURE}/derivations.json" <<EOF_DRV
{
  "${top}": {
    "name": "top",
    "system": "",
    "outputs": { "out": { "path": "00000000000000000000000000000000-top" } },
    "inputs": { "drvs": {} }
  }
}
EOF_DRV

	run_sut "${out}" "${err}" --flake-dir "${repo}" --host testhost
	assert_rc "missing host system" 2 "${err}"
	assert_contains "missing host system" "${err}" "could not resolve the system"

	pass
}

test_non_decisive_output_probe_warns_only() {
	local repo="${TMP_SANDBOX}/repo-warn"
	local out="${TMP_SANDBOX}/warn.out" err="${TMP_SANDBOX}/warn.err"
	init_repo "${repo}"
	new_fixture warn

	local top="/nix/store/00000000000000000000000000000000-top.drv"
	printf '%s\n' "${top}" >"${CACHE_COV_FIXTURE}/toplevel.drv"
	printf '{"substituters":["https://cache.nixos.org"],"extra-substituters":["https://dead.cache.invalid"]}\n' \
		>"${CACHE_COV_FIXTURE}/substituters.json"
	cat >"${CACHE_COV_FIXTURE}/derivations.json" <<EOF_DRV
{
  "${top}": {
    "name": "top",
    "system": "x86_64-linux",
    "outputs": { "out": { "path": "00000000000000000000000000000000-top" } },
    "inputs": { "drvs": {} }
  }
}
EOF_DRV
	cat >"${CACHE_COV_FIXTURE}/probe-codes.tsv" <<'EOF_PROBES'
https://cache.nixos.org/00000000000000000000000000000000.narinfo	200
https://dead.cache.invalid/00000000000000000000000000000000.narinfo	OMIT
EOF_PROBES

	run_sut "${out}" "${err}" --flake-dir "${repo}" --host testhost
	assert_rc "non-decisive output probe" 0 "${err}"
	assert_contains "warning emitted" "${err}" "warning: 1 narinfo probes returned no HTTP code"

	pass
}

test_cli_validation_and_lock_errors
test_all_substitutable_stops_walk
test_multi_output_partial_serve_descends
test_seven_way_classification_and_extra_substituters
test_inconclusive_stock_probe_fails_closed
test_missing_host_system_fails_closed
test_non_decisive_output_probe_warns_only

missing=()
while IFS= read -r line; do
	fn="${line##* }"
	[[ ${fn} == test_* ]] || continue
	ran=0
	for name in "${tests_ran[@]}"; do
		if [[ ${name} == "${fn}" ]]; then
			ran=1
			break
		fi
	done
	[[ ${ran} -eq 1 ]] || missing+=("${fn}")
done < <(declare -F)

if [[ ${#missing[@]} -gt 0 ]]; then
	printf 'classification.sh: defined but never reached pass: %s\n' "${missing[*]}" >&2
	printf 'classification.sh: add it to the invocation list above, or delete it.\n' >&2
	exit 1
fi

printf '%d passed\n' "${tests_passed}"
