#!/bin/sh
# Buildroot post-build hook: apply per-board rootfs overlays selected by
# RK_POST_OVERLAY in the active BoardConfig.
set -eu

TARGET_DIR="${1:-${TARGET_DIR:-}}"
if [ -z "$TARGET_DIR" ]; then
	echo "post-build: TARGET_DIR is not set" >&2
	exit 1
fi

if [ -z "${RK_POST_OVERLAY:-}" ]; then
	exit 0
fi

if [ -z "${RK_PROJECT_BOARD_DIR:-}" ]; then
	echo "post-build: RK_PROJECT_BOARD_DIR is not set" >&2
	exit 1
fi

for overlay in $RK_POST_OVERLAY; do
	src="$RK_PROJECT_BOARD_DIR/overlay/$overlay"
	if [ -d "$src" ]; then
		echo "Applying rootfs overlay: $src"
		rsync -a --ignore-times --keep-dirlinks \
			--chmod=u=rwX,go=rX --exclude .empty \
			"$src"/ "$TARGET_DIR"/
	else
		echo "post-build: overlay directory not found: $src" >&2
	fi
done
