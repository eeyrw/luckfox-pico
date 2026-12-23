#!/bin/bash
# Assemble the fastboot FIT boot image (eROFS or romfs rootfs in boot slot).
set -e

: "${HOOK_FS_TYPE:?HOOK_FS_TYPE is not set}"
: "${HOOK_SOURCE_DIR:?HOOK_SOURCE_DIR is not set}"
: "${HOOK_DST_IMAGE:?HOOK_DST_IMAGE is not set}"
: "${HOOK_OUTPUT_IMAGE:?HOOK_OUTPUT_IMAGE is not set}"
: "${HOOK_FASTBOOT_DIR:?HOOK_FASTBOOT_DIR is not set}"
: "${HOOK_PC_TOOLS_DIR:?HOOK_PC_TOOLS_DIR is not set}"
: "${HOOK_CHIP:?HOOK_CHIP is not set}"
: "${HOOK_ARCH:?HOOK_ARCH is not set}"
: "${HOOK_KERNEL_DTS:?HOOK_KERNEL_DTS is not set}"

SOLUTION_DIR=$(cd "$(dirname "$0")/.." && pwd)
export PATH="$HOOK_PC_TOOLS_DIR:$PATH"

kernel_dtb_file="$HOOK_FASTBOOT_DIR/${HOOK_KERNEL_DTS%.dts}.dtb"
fit_optional="${HOOK_FIT_OPTIONAL_PARAM:-}"
ramdisk_partition="${HOOK_RAMDISK_PARTITION:-n}"

case "$HOOK_FS_TYPE" in
erofs)
	if [ "$HOOK_BOOT_MEDIUM" = "spi_nand" ]; then
		"$HOOK_PC_TOOLS_DIR/compress_tool" -9 <"$HOOK_FASTBOOT_DIR/Image" >"$HOOK_FASTBOOT_DIR/Image.gz"
	else
		"$HOOK_PC_TOOLS_DIR/compress_tool" -f -5 <"$HOOK_FASTBOOT_DIR/Image" >"$HOOK_FASTBOOT_DIR/Image.gz"
	fi
	cp -fa "$SOLUTION_DIR/scripts/$HOOK_CHIP-boot-tb.its" "$HOOK_FASTBOOT_DIR/boot-tb.its"

	mkfs_erofs.sh "$HOOK_SOURCE_DIR" "$HOOK_FASTBOOT_DIR/rootfs_erofs.img"
	gzip -n -f -9 <"$HOOK_FASTBOOT_DIR/rootfs_erofs.img" >"$HOOK_FASTBOOT_DIR/rootfs_erofs.img.gz"

	if [ "$ramdisk_partition" = "y" ]; then
		cp -fa "$SOLUTION_DIR/scripts/$HOOK_CHIP-boot-tb-no-ramdisk.its" "$HOOK_FASTBOOT_DIR/boot-tb-no-ramdisk.its"
		cp -fa "$SOLUTION_DIR/scripts/$HOOK_CHIP-boot-tb-ramdisk.its" "$HOOK_FASTBOOT_DIR/boot-tb-ramdisk.its"
		"$HOOK_PC_TOOLS_DIR/mk-fitimage.sh" \
			"$HOOK_FASTBOOT_DIR/boot-tb-no-ramdisk.its" \
			"$(realpath "$HOOK_FASTBOOT_DIR/rootfs_erofs.img.gz")" \
			"$(realpath "$HOOK_FASTBOOT_DIR/Image.gz")" \
			"$(realpath "$kernel_dtb_file")" \
			"$(realpath "$HOOK_FASTBOOT_DIR/resource.img")" \
			"$HOOK_OUTPUT_IMAGE/boot.img" \
			"$HOOK_ARCH" \
			"$fit_optional"
		"$HOOK_PC_TOOLS_DIR/mk-fitimage.sh" \
			"$HOOK_FASTBOOT_DIR/boot-tb-ramdisk.its" \
			"$(realpath "$HOOK_FASTBOOT_DIR/rootfs_erofs.img.gz")" \
			"$(realpath "$HOOK_FASTBOOT_DIR/Image.gz")" \
			"$(realpath "$kernel_dtb_file")" \
			"$(realpath "$HOOK_FASTBOOT_DIR/resource.img")" \
			"$HOOK_DST_IMAGE" \
			"$HOOK_ARCH" \
			"$fit_optional"
	else
		"$HOOK_PC_TOOLS_DIR/mk-fitimage.sh" \
			"$HOOK_FASTBOOT_DIR/boot-tb.its" \
			"$(realpath "$HOOK_FASTBOOT_DIR/rootfs_erofs.img.gz")" \
			"$(realpath "$HOOK_FASTBOOT_DIR/Image.gz")" \
			"$(realpath "$kernel_dtb_file")" \
			"$(realpath "$HOOK_FASTBOOT_DIR/resource.img")" \
			"$HOOK_DST_IMAGE" \
			"$HOOK_ARCH" \
			"$fit_optional"
	fi
	;;
romfs)
	"$HOOK_PC_TOOLS_DIR/compress_tool" <"$HOOK_FASTBOOT_DIR/Image" >"$HOOK_FASTBOOT_DIR/Image.gz"
	cp -fa "$SOLUTION_DIR/scripts/$HOOK_CHIP-boot-tb.its" "$HOOK_FASTBOOT_DIR/boot-tb.its"

	mkfs_romfs.sh "$HOOK_SOURCE_DIR" "$HOOK_FASTBOOT_DIR/rootfs_romfs.img"
	gzip -n -f -9 <"$HOOK_FASTBOOT_DIR/rootfs_romfs.img" >"$HOOK_FASTBOOT_DIR/rootfs_romfs.img.gz"

	"$HOOK_PC_TOOLS_DIR/mk-fitimage.sh" \
		"$HOOK_FASTBOOT_DIR/boot-tb.its" \
		"$(realpath "$HOOK_FASTBOOT_DIR/rootfs_romfs.img.gz")" \
		"$(realpath "$HOOK_FASTBOOT_DIR/Image.gz")" \
		"$(realpath "$kernel_dtb_file")" \
		"$(realpath "$HOOK_FASTBOOT_DIR/resource.img")" \
		"$HOOK_DST_IMAGE" \
		"$HOOK_ARCH" \
		"$fit_optional"
	;;
*)
	echo "$0: unsupported fastboot boot filesystem: $HOOK_FS_TYPE" >&2
	exit 1
	;;
esac
