#!/bin/bash
# Merge ordered Buildroot config fragments into a generated .config.
#
# Usage:
#   merge-buildroot-fragments.sh <base-config> <output-config> <fragment>...
#
# Later fragments override earlier ones. Entries use normal Buildroot Kconfig
# syntax, e.g.:
#   BR2_PACKAGE_PYTHON3=y
#   BR2_PACKAGE_PYTHON_SERIAL=y
#   # BR2_PACKAGE_FOO is not set
set -euo pipefail

if [ "$#" -lt 3 ]; then
	echo "Usage: $0 <base-config> <output-config> <fragment>..." >&2
	exit 1
fi

base=$1
output=$2
shift 2

[ -f "$base" ] || { echo "merge-buildroot-fragments: missing base config: $base" >&2; exit 1; }

tmp=$(mktemp "${TMPDIR:-/tmp}/br-frag.XXXXXX")
cleanup() { rm -f "$tmp" "${tmp}.next"; }
trap cleanup EXIT

cp -f "$base" "$tmp"
for fragment in "$@"; do
	[ -f "$fragment" ] || { echo "merge-buildroot-fragments: missing fragment: $fragment" >&2; exit 1; }
	# Collect symbol names from the fragment, drop those symbols from the
	# current config, then append the fragment lines so it wins.
	awk '
		FNR == NR {
			line = $0
			sub(/\r$/, "", line)
			if (line ~ /^# [A-Za-z0-9_]+ is not set[[:space:]]*$/) {
				split(line, parts, /[[:space:]]+/)
				keys[parts[2]] = 1
			} else if (line ~ /^[A-Za-z0-9_]+=/) {
				key = line
				sub(/=.*/, "", key)
				keys[key] = 1
			}
			next
		}
		{
			line = $0
			sub(/\r$/, "", line)
			if (line ~ /^# [A-Za-z0-9_]+ is not set[[:space:]]*$/) {
				split(line, parts, /[[:space:]]+/)
				if (parts[2] in keys) next
			} else if (line ~ /^[A-Za-z0-9_]+=/) {
				key = line
				sub(/=.*/, "", key)
				if (key in keys) next
			}
			print $0
		}
	' "$fragment" "$tmp" >"${tmp}.next"
	mv -f "${tmp}.next" "$tmp"
	printf '\n# --- solution fragment: %s ---\n' "$(basename "$fragment")" >>"$tmp"
	grep -v '^[[:space:]]*$' "$fragment" >>"$tmp"
done

cp -f "$tmp" "$output"
