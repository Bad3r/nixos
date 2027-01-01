# shellcheck shell=bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
cd "$root"

doc_file="docs/reference/mcp-tools.md"
tmp_expected=$(mktemp)
tmp_diff=$(mktemp)
tmp_source=$(mktemp -d)
trap 'rm -rf "$tmp_expected" "$tmp_diff" "$tmp_source"' EXIT
# The docs need nothing from secrets/, which not every clone can fetch. The
# copy holds the tracked files, and that submodule as an empty folder.
git ls-files -z | tar --create --null --no-recursion --ignore-failed-read --files-from=- |
	tar --extract --directory="$tmp_source"

features='nix-command flakes pipe-operators'
print_regenerate_command() {
	echo "Regenerate with:" >&2
	# >| (POSIX clobber-override) instead of zsh-only >!: mktemp
	# pre-creates the file, so plain > breaks under noclobber.
	echo "  tmp=\$(mktemp) && nix eval --extra-experimental-features '$features' --raw \".#lib.agents.mcp.docs.referenceMarkdown\" >| \"\$tmp\" && mv \"\$tmp\" $doc_file" >&2
}

# Features are passed explicitly so the hook does not depend on
# the invoking host's nix.conf feature list.
if ! nix eval --accept-flake-config --extra-experimental-features "$features" \
	--raw "path:$tmp_source#lib.agents.mcp.docs.referenceMarkdown" >"$tmp_expected"; then
	echo "✗ Failed to generate expected MCP docs markdown." >&2
	print_regenerate_command
	exit 1
fi

if cmp -s "$tmp_expected" "$doc_file"; then
	exit 0
fi

echo "" >&2
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" >&2
echo "❌ Error: docs/reference/mcp-tools.md is out of sync with agents.mcp" >&2
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" >&2
echo "" >&2
echo "Short diff preview:" >&2
if diff -u --label "$doc_file(expected)" "$tmp_expected" --label "$doc_file" "$doc_file" >"$tmp_diff"; then
	:
fi
head -n 40 "$tmp_diff" | sed 's/^/    /' >&2 || true
echo "" >&2
print_regenerate_command
echo "Then stage docs/reference/mcp-tools.md and commit normally." >&2
exit 1
