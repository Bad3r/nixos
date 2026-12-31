# shellcheck shell=bash
# modules/agents/claude-code/checks.nix sets the paths of what this tests.
# shellcheck disable=SC2154
patch() { "$repl_wall_clock_patch" "$1"; }

# binary NAME DEFINE...
binary() {
	local name=$1
	shift
	$CC -Wl,--build-id=none "$@" "$source_file" -o "$name"
}

binary claude
binary expected -DWALL_CLOCK=60000
patch claude
cmp claude expected
[ -x claude ]

# A second switch finds the patch in place and rewrites nothing.
inode=$(stat -c %i claude)
patch claude
[ "$(stat -c %i claude)" = "$inode" ]

# A binary patched to another limit takes the new one.
binary retuned -DWALL_CLOCK=45000
patch retuned
cmp retuned expected

# Another constant and immediate directly before the pair do not hide it.
binary neighbour -DNEIGHBOURS=1
binary neighbour-expected -DNEIGHBOURS=1 -DWALL_CLOCK=60000
patch neighbour
cmp neighbour neighbour-expected

# refused NAME: the patch fails and leaves the binary alone.
refused() {
	cp "$1" before
	if patch "$1"; then
		echo "FAIL: $1 was accepted" >&2
		exit 1
	fi
	cmp "$1" before
}

# Another maximum, an ambiguous match, and a copy that does not start.
binary other-limit -DMAX_TIMEOUT=500000
refused other-limit
binary double -DCOPIES=2
refused double
binary broken -DSTATUS=1
refused broken
printf '#!%s\n' "$runtime_shell" >script
chmod 755 script
refused script
[ -z "$(find . -name '*.repl-wall-clock-*')" ]
touch "$out"
