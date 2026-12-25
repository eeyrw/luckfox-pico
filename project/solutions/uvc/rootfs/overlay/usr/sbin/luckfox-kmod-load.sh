#!/bin/sh
# Board-level kernel module loader for Luckfox RV1106.
#
# Loads the vendor module bundle that matches the running kernel release:
#   /oem/usr/ko/<uname -r>/insmod_ko.sh   if present
#   /oem/usr/ko/insmod_ko.sh              otherwise
#
# This is a board/BSP concern, not an application bootstrap concern.

set -u

KVER=$(uname -r)
BASE=${LUCKFOX_KO_DIR:-/oem/usr/ko}
if [ -d "$BASE/$KVER" ]; then
	DIR="$BASE/$KVER"
else
	DIR="$BASE"
fi

if [ ! -f "$DIR/insmod_ko.sh" ]; then
	echo "luckfox-kmod: loader not found: $DIR/insmod_ko.sh" >&2
	exit 1
fi

CHECK_MOD="$DIR/sc3336.ko"
[ -f "$CHECK_MOD" ] || CHECK_MOD=$(ls "$DIR"/*.ko 2>/dev/null | head -n 1)
if [ -z "${CHECK_MOD:-}" ] || [ ! -f "$CHECK_MOD" ]; then
	echo "luckfox-kmod: no kernel modules found in $DIR" >&2
	exit 1
fi

if ! strings "$CHECK_MOD" | grep -q "^vermagic=$KVER "; then
	echo "luckfox-kmod: module vermagic does not match running kernel $KVER ($CHECK_MOD)" >&2
	exit 2
fi

if [ -d /sys/module/sc3336 ] && [ -d /sys/module/video_rkisp ] && \
   [ -d /sys/module/rockit ] && [ -d /sys/module/rknpu ] && \
   [ -d /sys/module/st7565_dual ]; then
	echo "luckfox-kmod: camera/ISP/MPP/NPU modules already loaded"
	exit 0
fi

cd "$DIR" || exit 1
sh ./insmod_ko.sh
