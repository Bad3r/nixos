# shellcheck shell=bash
# modules/agents/claude-code/checks.nix sets the paths of what this tests.
# shellcheck disable=SC2154
patch() { "$telemetry_gates_patch" "$1"; }

# Every gate as 2.1.357 compiles it: the code before the changed bytes,
# those bytes stock and patched, and the code after them.
# code-review eval run
eval=('\x55\xe8\x94\xdc\xf1\xfa\x85\xc0\x0f\x84\x89\x00\x00\x00' '\x49\x8b' '\xeb\x59' '\xb5\x68\xb2\xd5\xff\x48\x89\x34\x24\xe8\xea\xb8\x7b\xfa\x49\x85\x45\x68\x75\x4b\x81\x78\x0c\xaf\xb9\xff\xff\x75\x42\x41\xf6\x85\xbd\xfe\xd9\xff\x01\x75\x38\x48\x89\xc7\x41\x8d\x4e\x0a\x41\x8d\x56\x06\x48\x8b\x34\x24\x49\x89\xc8\xe8\x92\x65\x7c\xfa\xbf\xfc\x9d\x73\x01\xe8\xbc\x5f\x34\xfa\x49\xba\x70\x61\x79\x6c\x6c\x6f\x61\x64\xe8\xbf\x2d\x3a\xfa\x75\x2e\x41\x8d\x46\x01\xeb\x2a')
# saved flags in blocking gates
saved=('\xe8\xf4\x99\x7a\xfd\xe8\x28\x7a\x71\xfd' '\x75\x5d' '\xeb\x5d' '\x48\x85\xdb\x74\xc8\x49\x85\x5d\x68\x75\xc2\x8b\x43\x0c\x0d\x00\x00\x80\x00\x3d\xaf\xb9\xff\xff\x75\xb8\x48\x63\xc0\x49\x8d\x8d\x84\x1f\x14\x00\x48\x8d\x0c\x81\x8b\x09\x4d\x8b\xa5\x68\x18\x00\x00\x49\x01\xcc\x4c\x89\xfe\x48\x89\xdf\x41\xff\xd4\x48\x83\xf8\x07\x0f\x94\xc0')
# Remote Control
remote=('\xe8\x5e\x7a\x03\xfc\xe8\xb9\xd0\xb3\xfb' '\x0f\x85' '\x90\xe9' '\xbc\x00\x00\x00\xe8\x2e\xe9\x6b\xfe\x48\x83\xf8\x02\x75\x05\xe8\xf1\xa2\xfa\xfb\x48\x83\xf8\x0a\x76\x67\x49\x39\x45\xf8\x74\x61')
# remote-control --only-plugins
plugins=('\x48\x8b\x7d\x98\xe8\xc3\x65\xa3\xfe\x48\x8b\x7d\x98\xe8\x84\x00\xb1\xf7\x85\xc0' '\x74\x1c' '\xeb\x1c' '\xbf\x2a\xf4\x02\x00\xe8\x86\x08\x3a\xf7\x41\x8d\x76\x0a\xe8\xe5\xe8\xee\xf9\x48\x8b\x75\xe8\xe9')
stock() { printf '%s' "$1$2$4"; }
patched() { printf '%s' "$1$3$4"; }

# binary NAME EXIT_STATUS CODE...: a script that carries gate bytes.
binary() {
	local name=$1 status=$2
	shift 2
	printf '#!%s\nexit %s\n' "$runtime_shell" "$status" >"$name"
	printf '%b' "$@" >>"$name"
	chmod 755 "$name"
}

all=("$(stock "${eval[@]}")" "$(stock "${saved[@]}")" "$(stock "${remote[@]}")" "$(stock "${plugins[@]}")")
binary claude 0 "${all[@]}"
binary expected 0 "$(patched "${eval[@]}")" "$(patched "${saved[@]}")" \
	"$(patched "${remote[@]}")" "$(patched "${plugins[@]}")"
patch claude
cmp claude expected
[ -x claude ]

# A second switch finds the patches in place and rewrites nothing.
inode=$(stat -c %i claude)
patch claude
[ "$(stat -c %i claude)" = "$inode" ]

# fails CODE NAME EXPECTED: the patch exits CODE and leaves EXPECTED.
fails() {
	local want=$1 name=$2 expected=$3 status=0
	patch "$name" || status=$?
	if [ "$status" -ne "$want" ]; then
		echo "FAIL: $name exited $status, expected $want" >&2
		exit 1
	fi
	cmp "$name" "$expected"
}

# A gate that is missing or ambiguous stays stock, the others are patched.
binary missing 0 "${all[@]:1}"
binary missing-expected 0 "$(patched "${saved[@]}")" "$(patched "${remote[@]}")" "$(patched "${plugins[@]}")"
fails 4 missing missing-expected
inode=$(stat -c %i missing)
fails 4 missing missing-expected
[ "$(stat -c %i missing)" = "$inode" ]
binary double 0 "${all[0]}" "${all[@]}"
binary double-expected 0 "${all[0]}" "${all[0]}" \
	"$(patched "${saved[@]}")" "$(patched "${remote[@]}")" "$(patched "${plugins[@]}")"
fails 4 double double-expected

# No gate at all, or a copy that does not start, leaves the binary alone.
binary none 0
cp none none-expected
fails 4 none none-expected
binary broken 1 "${all[@]}"
cp broken broken-expected
fails 1 broken broken-expected
[ -z "$(find . -name '*.telemetry-gates-*')" ]
touch "$out"
