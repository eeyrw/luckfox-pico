#!/bin/bash
# Flash firmware/images to a Rockchip board in Loader/Maskrom mode.
set -euo pipefail

SDK_DIR=$(cd "$(dirname "$(realpath "$0")")/.." && pwd)
UPGRADETOOL="$SDK_DIR/tools/linux/Linux_Upgrade_Tool/upgrade_tool"
ROCKDEV_DIR="$SDK_DIR/output/image"
LOADER="$ROCKDEV_DIR/download.bin"
PARAMETER="$ROCKDEV_DIR/parameter.txt"
UBOOT="$ROCKDEV_DIR/uboot.img"
TRUST="$ROCKDEV_DIR/trust.img"
BOOT="$ROCKDEV_DIR/boot.img"
RECOVERY="$ROCKDEV_DIR/recovery.img"
OEM="$ROCKDEV_DIR/oem.img"
MISC="$ROCKDEV_DIR/misc.img"
ROOTFS="$ROCKDEV_DIR/rootfs.img"
USERDATA="$ROCKDEV_DIR/userdata.img"
UPDATE="$ROCKDEV_DIR/update.img"

die() {
	echo "rkflash.sh: $*" >&2
	exit 1
}

[ -x "$UPGRADETOOL" ] || die "upgrade_tool not found or not executable: $UPGRADETOOL"

if [ "$#" -eq 0 ]; then
	echo "flash all images as default"
	FLASH_TYPE=all
else
	FLASH_TYPE=$1
fi

require_file() {
	[ -f "$1" ] || die "image not found: $1"
}

case "$FLASH_TYPE" in
all | update)
	require_file "$UPDATE"
	"$UPGRADETOOL" uf "$UPDATE"
	;;
tb)
	require_file "$LOADER"
	require_file "$PARAMETER"
	require_file "$UBOOT"
	require_file "$BOOT"
	"$UPGRADETOOL" ul -noreset "$LOADER"
	"$UPGRADETOOL" di -p "$PARAMETER"
	"$UPGRADETOOL" di -uboot "$UBOOT"
	"$UPGRADETOOL" di -b "$BOOT"
	"$UPGRADETOOL" rd
	;;
loader)
	[ -z "${2:-}" ] || LOADER=$2
	require_file "$LOADER"
	echo "flash loader: $LOADER"
	"$UPGRADETOOL" ul "$LOADER"
	;;
uboot)
	[ -z "${2:-}" ] || UBOOT=$2
	require_file "$UBOOT"
	echo "flash uboot: $UBOOT"
	"$UPGRADETOOL" di -uboot "$UBOOT"
	;;
boot)
	[ -z "${2:-}" ] || BOOT=$2
	require_file "$BOOT"
	echo "flash boot: $BOOT"
	"$UPGRADETOOL" di -b "$BOOT"
	"$UPGRADETOOL" rd
	;;
oem)
	[ -z "${2:-}" ] || OEM=$2
	require_file "$OEM"
	echo "flash oem: $OEM"
	"$UPGRADETOOL" di -oem "$OEM"
	;;
userdata)
	[ -z "${2:-}" ] || USERDATA=$2
	require_file "$USERDATA"
	echo "flash userdata: $USERDATA"
	"$UPGRADETOOL" di -userdata "$USERDATA"
	;;
rootfs)
	[ -z "${2:-}" ] || ROOTFS=$2
	require_file "$ROOTFS"
	echo "flash rootfs: $ROOTFS"
	"$UPGRADETOOL" di -rootfs "$ROOTFS"
	;;
rd)
	"$UPGRADETOOL" rd
	;;
erase)
	[ -z "${2:-}" ] || LOADER=$2
	require_file "$LOADER"
	"$UPGRADETOOL" EF "$LOADER"
	;;
*)
	die "unknown flash target '$FLASH_TYPE'"
	;;
esac
