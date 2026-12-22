#!/bin/sh
# Buildroot post-build hook: apply per-board and per-solution rootfs overlays
# selected by RK_POST_OVERLAY in the active BoardConfig.
#
# Entries can be:
#   - a name under project/rootfs/overlays/<name>
#   - a path relative to the project root, e.g. solutions/uvc/rootfs/overlay
#   - an absolute path
set -eu

TARGET_DIR="${1:-${TARGET_DIR:-}}"
if [ -z "$TARGET_DIR" ]; then
	echo "post-build: TARGET_DIR is not set" >&2
	exit 1
fi

if [ -z "${RK_POST_OVERLAY:-}" ]; then
	exit 0
fi

PROJECT_ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
OVERLAY_ROOT="$PROJECT_ROOT/rootfs/overlays"

resolve_overlay() {
	local overlay=$1
	case "$overlay" in
	/*)
		printf '%s\n' "$overlay"
		;;
	*)
		if [ -d "$OVERLAY_ROOT/$overlay" ]; then
			printf '%s\n' "$OVERLAY_ROOT/$overlay"
		elif [ -d "$PROJECT_ROOT/$overlay" ]; then
			printf '%s\n' "$PROJECT_ROOT/$overlay"
		else
			printf '%s\n' "$OVERLAY_ROOT/$overlay"
		fi
		;;
	esac
}

for overlay in $RK_POST_OVERLAY; do
	src=$(resolve_overlay "$overlay")
	if [ -d "$src" ]; then
		echo "Applying rootfs overlay: $src"
		rsync -a --ignore-times --keep-dirlinks \
			--chmod=u=rwX,go=rX --exclude .empty \
			"$src"/ "$TARGET_DIR"/
	else
		echo "post-build: overlay directory not found: $src" >&2
		exit 1
	fi
done
