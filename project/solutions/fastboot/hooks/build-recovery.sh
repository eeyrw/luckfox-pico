#!/bin/bash
# Build the fastboot recovery FIT image (eROFS tiny ramdisk in boot slot).
set -e

: "${HOOK_RAMDISK_DIR:?HOOK_RAMDISK_DIR is not set}"
: "${HOOK_RAMDISK_TINY_ROOTFS:?HOOK_RAMDISK_TINY_ROOTFS is not set}"
: "${HOOK_OUTPUT_IMAGE:?HOOK_OUTPUT_IMAGE is not set}"
: "${HOOK_CHIP:?HOOK_CHIP is not set}"
: "${HOOK_ARCH:?HOOK_ARCH is not set}"
: "${HOOK_KERNEL_DTS:?HOOK_KERNEL_DTS is not set}"
: "${HOOK_PC_TOOLS_DIR:?HOOK_PC_TOOLS_DIR is not set}"

if [ "$HOOK_ARCH" != "arm" ]; then
	echo "$0: fastboot recovery only supports arm, got $HOOK_ARCH" >&2
	exit 1
fi

SOLUTION_DIR=$(cd "$(dirname "$0")/.." && pwd)
export PATH="$HOOK_PC_TOOLS_DIR:$PATH"

ramdisk_dir="$HOOK_RAMDISK_DIR"
kernel_image="$ramdisk_dir/Image.gz"
kernel_dtb_file="$ramdisk_dir/${HOOK_KERNEL_DTS%.dts}.dtb"

gzip -9 -c "$ramdisk_dir/Image" >"$kernel_image"
cp -fa "$SOLUTION_DIR/scripts/$HOOK_CHIP-boot-tb.its" "$ramdisk_dir/boot4recovery.its"
mkfs_erofs.sh "$HOOK_RAMDISK_TINY_ROOTFS" "$ramdisk_dir/recovery_erofs.img"
gzip -n -f -9 <"$ramdisk_dir/recovery_erofs.img" >"$ramdisk_dir/recovery_erofs.img.gz"

mkdir -p "$HOOK_OUTPUT_IMAGE"
"$HOOK_PC_TOOLS_DIR/mk-fitimage.sh" \
	"$ramdisk_dir/boot4recovery.its" \
	"$ramdisk_dir/recovery_erofs.img.gz" \
	"$kernel_image" \
	"$kernel_dtb_file" \
	"$ramdisk_dir/resource.img" \
	"$HOOK_OUTPUT_IMAGE/recovery.img" \
	"$HOOK_ARCH" \
	"${HOOK_FIT_OPTIONAL_PARAM:-}"
