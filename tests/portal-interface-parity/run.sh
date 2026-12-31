# shellcheck shell=bash
# portalInterfaceParity in modules/hosts/common/checks.nix sets the variables of each check.
# shellcheck disable=SC2154
set -euo pipefail

expected_file="$TMPDIR/expected"
actual_unsorted="$TMPDIR/actual-unsorted"
actual_file="$TMPDIR/actual"

if [ ! -f "$portal_file" ]; then
	echo "$check_name: missing $portal_file" >&2
	exit 1
fi

interface_line_count=$(awk '$0 ~ /^Interfaces=/ { count += 1 } END { print count + 0 }' "$portal_file")
if [ "$interface_line_count" -ne 1 ]; then
	echo "$check_name: expected one Interfaces= line in $portal_file, found $interface_line_count" >&2
	exit 1
fi

interfaces_value=$(awk '$0 ~ /^Interfaces=/ { print substr($0, 12) }' "$portal_file")
if [ -z "$interfaces_value" ]; then
	echo "$check_name: Interfaces= is empty in $portal_file" >&2
	exit 1
fi

# Portal metadata uses a semicolon-delimited list; permit one
# trailing delimiter while rejecting repeated or interior delimiters.
case "$interfaces_value" in
*';') interfaces_value=${interfaces_value%;} ;;
esac
if [ -z "$interfaces_value" ]; then
	echo "$check_name: Interfaces= has no interface values in $portal_file" >&2
	exit 1
fi

empty_interface_count=$(awk -F ';' '{ for (i = 1; i <= NF; i++) if ($i == "") count += 1 } END { print count + 0 }' <<<"$interfaces_value")
if [ "$empty_interface_count" -ne 0 ]; then
	echo "$check_name: Interfaces= contains an empty entry in $portal_file" >&2
	exit 1
fi

awk -F ';' '{ for (i = 1; i <= NF; i++) print $i }' <<<"$interfaces_value" >"$actual_unsorted"
duplicate_interfaces=$(sort "$actual_unsorted" | uniq -d)
if [ -n "$duplicate_interfaces" ]; then
	echo "$check_name: Interfaces= contains duplicate entries:" >&2
	printf '%s\n' "$duplicate_interfaces" >&2
	exit 1
fi

if [ "${#expected_interfaces[@]}" -eq 0 ]; then
	: >"$expected_file"
else
	printf '%s\n' "${expected_interfaces[@]}" | sort -u >"$expected_file"
fi
sort -u "$actual_unsorted" >"$actual_file"

if "$require_expected_subset"; then
	missing_interfaces=$(comm -23 "$expected_file" "$actual_file")
	if [ -n "$missing_interfaces" ]; then
		echo "$check_name: packaged $portal_name.portal is missing expected interfaces:" >&2
		printf '%s\n' "$missing_interfaces" >&2
		exit 1
	fi
fi

if "$require_actual_subset"; then
	unexpected_interfaces=$(comm -13 "$expected_file" "$actual_file")
	if [ -n "$unexpected_interfaces" ]; then
		echo "$check_name: packaged $portal_name.portal advertises interfaces without explicit policy:" >&2
		printf '%s\n' "$unexpected_interfaces" >&2
		exit 1
	fi
fi

printf 'ok: %s.portal Interfaces= satisfies comparison against %s expected interfaces\n' "$portal_name" "${#expected_interfaces[@]}" >"$out"
