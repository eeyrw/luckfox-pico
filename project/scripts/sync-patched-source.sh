#!/bin/bash
# Build a board-local source tree from a pristine vendor baseline plus the
# project patch series. The vendor tree is never modified.
#
# Usage:
#   sync-patched-source.sh <label> <vendor-dir> <work-dir> <patch-dir[s]> <manifest> [overlay-dir[s]]
#
# Overlay directories are copied into the prepared work tree (solution-owned
# kernel source additions such as fastboot builtin drivers) after patches.
#
# <patch-dir[s]> is an ordered list of directories. Each directory supplies
# either a "series" file or all *.patch files in filename order. Patches are
# applied in directory order (common patches first, then solution patches).
set -euo pipefail

if [ "$#" -lt 5 ] || [ "$#" -gt 6 ]; then
	echo "Usage: $0 <label> <vendor-dir> <work-dir> <patch-dir[s]> <manifest> [overlay-dir[s]]" >&2
	exit 1
fi

label=$1
vendor_dir=$(realpath "$2")
work_dir=$3
patch_dirs_arg=$4
manifest=$5
overlay_dirs_arg=${6:-}

[ -d "$vendor_dir" ] || { echo "$label: vendor source not found: $vendor_dir" >&2; exit 1; }
command -v patch >/dev/null 2>&1 || { echo "$label: patch utility not found" >&2; exit 1; }

project_root=$(cd "$(dirname "$0")/.." && pwd)
display_path() {
	local p=$1
	printf '%s' "${p#"$project_root"/}"
}

read -r -a patch_dirs <<<"$patch_dirs_arg" || true
if [ "${#patch_dirs[@]}" -eq 0 ]; then
	echo "$label: no patch directories specified" >&2
	exit 1
fi

patch_roots=()
patch_files=()
for raw_dir in "${patch_dirs[@]}"; do
	[ -d "$raw_dir" ] || { echo "$label: patch directory not found: $raw_dir" >&2; exit 1; }
	patch_dir=$(realpath "$raw_dir")
	patch_roots+=("$patch_dir")
	if [ -f "$patch_dir/series" ]; then
		while IFS= read -r line || [ -n "$line" ]; do
			line=${line%%#*}
			line=$(printf '%s' "$line" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
			[ -n "$line" ] && patch_files+=("$patch_dir/$line")
		done <"$patch_dir/series"
	else
		while IFS= read -r name; do
			[ -n "$name" ] && patch_files+=("$patch_dir/$name")
		done < <(find "$patch_dir" -maxdepth 1 -type f -name '*.patch' -printf '%f\n' | LC_ALL=C sort)
	fi
done

for pf in "${patch_files[@]}"; do
	[ -f "$pf" ] || { echo "$label: patch not found: $pf" >&2; exit 1; }
done

overlay_roots=()
overlay_dirs=()
if [ -n "$overlay_dirs_arg" ]; then
	read -r -a overlay_dirs <<<"$overlay_dirs_arg"
fi
for raw_dir in "${overlay_dirs[@]}"; do
	[ -d "$raw_dir" ] || { echo "$label: kernel source overlay not found: $raw_dir" >&2; exit 1; }
	overlay_roots+=("$(realpath "$raw_dir")")
done

# Untracked or ignored build artifacts in the vendor tree would leak into the
# hardlinked worktree, so reject those. Tracked local edits are folded into
# the source key (for example a defconfig saved by an explicit kernelconfig run).
source_key=""
if git_root=$(git -C "$vendor_dir" rev-parse --show-toplevel 2>/dev/null); then
	rel=${vendor_dir#"$git_root"/}
	if [ "$rel" != "$vendor_dir" ] && [ -n "$rel" ]; then
		untracked_status=$(git -C "$git_root" status --porcelain --ignored -- "$rel" | grep -E '^(\?\?|!!)' || true)
		if [ -n "$untracked_status" ]; then
			echo "$label: vendor tree has untracked build artifacts: $vendor_dir" >&2
			echo "$untracked_status" | head -20 >&2
			echo "$label: remove them (git clean -fdx '$rel') before building" >&2
			exit 1
		fi
		base_rev=$(git -C "$git_root" rev-parse "HEAD:$rel")
		local_diff=$(git -C "$git_root" diff HEAD --binary -- "$rel" | sha256sum | awk '{print $1}')
		source_key="$base_rev $local_diff"
	fi
fi
if [ -z "$source_key" ]; then
	source_key=$(cd "$vendor_dir" && find . -type f -printf '%P %s\n' | LC_ALL=C sort | sha256sum | awk '{print $1}')
fi

patch_key=$(
	{
		for pf in "${patch_files[@]}"; do
			sha256sum "$pf"
		done
		for pd in "${patch_roots[@]}"; do
			if [ -f "$pd/series" ]; then
				sha256sum "$pd/series"
			fi
		done
	} | sha256sum | awk '{print $1}'
)
overlay_key=$(
	{
		for od in "${overlay_roots[@]}"; do
			printf '%s\n' "$od"
			find "$od" -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum
		done
	} | sha256sum | awk '{print $1}'
)
stamp=$(printf '%s\n%s\n%s\n%s\n%s\n%s\n' "$label" "$source_key" "$patch_key" "$patch_dirs_arg" "$overlay_dirs_arg" "$overlay_key" | sha256sum | awk '{print $1}')

if [ -d "$work_dir" ] && [ -f "$work_dir/.project-source.stamp" ] &&
	[ "$(cat "$work_dir/.project-source.stamp")" = "$stamp" ] && [ -f "$manifest" ]; then
	echo "[$label] patched source up to date: $work_dir"
	exit 0
fi

tmp="${work_dir}.tmp.$$"
manifest_tmp="${manifest}.tmp.$$"
cleanup() { rm -rf "$tmp" "$manifest_tmp"; }
trap cleanup EXIT

rm -rf "$tmp"
mkdir -p "$tmp"
if ! cp -al "$vendor_dir/." "$tmp/" 2>/dev/null; then
	rm -rf "$tmp"
	mkdir -p "$tmp"
	cp -a "$vendor_dir/." "$tmp/"
fi

mkdir -p "$(dirname "$manifest")"
: >"$manifest_tmp"
for pf in "${patch_files[@]}"; do
	shown=$(display_path "$pf")
	echo "[$label] applying patch: $shown"
	(cd "$tmp" && patch -p1 --forward --batch --no-backup-if-mismatch -i "$pf")
	printf '%s %s\n' "$shown" "$(sha256sum "$pf" | awk '{print $1}')" >>"$manifest_tmp"
done
for od in "${overlay_roots[@]}"; do
	echo "[$label] applying source overlay: $(display_path "$od")"
	# Replace conflicting symlinks/files in the base tree before merging the
	# overlay; the vendor tree itself keeps its layout untouched.
	while IFS= read -r -d '' rel; do
		rel=${rel#./}
		src="$od/$rel"
		dst="$tmp/$rel"
		if [ -L "$dst" ]; then
			rm -f "$dst"
		elif [ -d "$src" ] && [ -e "$dst" ] && [ ! -d "$dst" ]; then
			rm -f "$dst"
		elif [ ! -d "$src" ] && [ -d "$dst" ] && [ ! -L "$dst" ]; then
			rm -rf "$dst"
		fi
	done < <(cd "$od" && find . -mindepth 1 -print0)
	cp -a "$od/." "$tmp/"
done
printf '%s\n' "$stamp" >"$tmp/.project-source.stamp"

old="${work_dir}.old.$$"
mkdir -p "$(dirname "$work_dir")"
if [ -e "$work_dir" ]; then
	mv "$work_dir" "$old"
fi
mv "$tmp" "$work_dir"
rm -rf "$old"
mv "$manifest_tmp" "$manifest"
trap - EXIT
echo "[$label] patched source ready: $work_dir (${#patch_files[@]} patches)"
