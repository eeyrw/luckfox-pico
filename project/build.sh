#!/bin/bash
set -eE

export LC_ALL=C
export LD_LIBRARY_PATH=

cmd=$(realpath $0)
COMMON_DIR=$(dirname $cmd)
PROJECT_TOP_DIR=$(realpath $COMMON_DIR/)
SDK_ROOT_DIR=$(realpath $COMMON_DIR/..)
PROJECT_TEMPLATE_DIR=${PROJECT_TOP_DIR}/scripts/templates
SDK_SYSDRV_DIR=${SDK_ROOT_DIR}/sysdrv
SDK_MEDIA_DIR=${SDK_ROOT_DIR}/media
SDK_APP_DIR=${PROJECT_TOP_DIR}/app
BOARD_CONFIG=$SDK_ROOT_DIR/.BoardConfig.mk
TARGET_PRODUCT_DIR=${PROJECT_TOP_DIR}/cfg
GLOBAL_ROOT_FILESYSTEM_NAME=rootfs
GLOBAL_OEM_NAME=oem
GLOBAL_FS_TYPE_SUFFIX=_fs_type
GLOBAL_INITRAMFS_BOOT_NAME=""
GLOBAL_PARTITIONS=""
GLOBAL_SDK_VERSION=""
BUILDROOT_VERSION=2025.02.21
BUILDROOT_EXTERNAL_DIR=${SDK_SYSDRV_DIR}/tools/board/buildroot/external
KERNEL_PATH=${SDK_SYSDRV_DIR}/source/kernel
UBOOT_PATH=${SDK_SYSDRV_DIR}/source/uboot/u-boot
#for custom rootfs
CUSTOM_ROOT=${SDK_ROOT_DIR}/custom_root

source "${PROJECT_TOP_DIR}/scripts/lib/common.sh"
unset_board_config
source "${SDK_SYSDRV_DIR}/tools/pc/toolkits/partition_common.sh"
LEGACY_BOARD_ID=""
if [ -e "$BOARD_CONFIG" ]; then
	LEGACY_BOARD_ID=$(board_id_from_config_name "$(basename "$(realpath "$BOARD_CONFIG")")")
fi
export LEGACY_BOARD_ID

# Allow selecting a BoardConfig without changing the .BoardConfig.mk symlink.
BOARD_CONFIG_ARG=""
REMAINING_ARGS=()
while [ $# -gt 0 ]; do
	case "$1" in
	--board | -b)
		if [ $# -lt 2 ]; then
			msg_error "--board requires a BoardConfig path or filename"
			exit 1
		fi
		BOARD_CONFIG_ARG="$2"
		shift 2
		;;
	--board=*)
		BOARD_CONFIG_ARG="${1#*=}"
		shift
		;;
	*)
		REMAINING_ARGS+=("$1")
		shift
		;;
	esac
done
set -- "${REMAINING_ARGS[@]}"

if [ -n "$BOARD_CONFIG_ARG" ]; then
	_resolved_board_config=""
	for _candidate in \
		"$BOARD_CONFIG_ARG" \
		"$SDK_ROOT_DIR/$BOARD_CONFIG_ARG" \
		"$TARGET_PRODUCT_DIR/$BOARD_CONFIG_ARG" \
		"$TARGET_PRODUCT_DIR/BoardConfig_IPC/$BOARD_CONFIG_ARG"; do
		if [ -f "$_candidate" ]; then
			_resolved_board_config=$(realpath "$_candidate")
			break
		fi
	done
	if [ -z "$_resolved_board_config" ]; then
		msg_error "Board config not found: $BOARD_CONFIG_ARG"
		exit 1
	fi
	BOARD_CONFIG="$_resolved_board_config"
fi

export RK_JOBS=$(($(getconf _NPROCESSORS_ONLN) / 2 + 1))
export RK_BUILD_VERSION_TYPE=RELEASE


source "${PROJECT_TOP_DIR}/scripts/lib/board.sh"
source "${PROJECT_TOP_DIR}/scripts/lib/rootfs.sh"
source "${PROJECT_TOP_DIR}/scripts/lib/package.sh"
source "${PROJECT_TOP_DIR}/scripts/lib/build.sh"

#=========================
# build targets
#=========================
trap 'err_handler' ERR
cd "$PROJECT_TOP_DIR"

case "${1:-}" in
help | -h | --help | usage)
	usage
	;;
esac

if [ "${1:-}" = "lunch" ]; then
	build_select_board LUNCH-FORCE
fi

if [ ! -e "$BOARD_CONFIG" ]; then
	if [ "$1" = "clean" ]; then
		msg_info "The $BOARD_CONFIG is missing, and the SDK has not been built yet."
		exit 1
	else
		build_select_board
	fi
fi
[ -f "$BOARD_CONFIG" ] && source "$BOARD_CONFIG"
export RK_BOARD_CONFIG_NAME=$(basename "$(realpath "$BOARD_CONFIG")")
export RK_PROJECT_BOARD_DIR=$(dirname "$(realpath "$BOARD_CONFIG")")
export RK_PROJECT_BOARD_CONFIG=$(realpath "$BOARD_CONFIG")
configure_board_output_paths

export SDK_ROOT_DIR=$SDK_ROOT_DIR
export RK_PROJECT_OUTPUT=$RK_OUTPUT_ROOT/out
export RK_PROJECT_TOP_DIR=$PROJECT_TOP_DIR
export RK_PROJECT_PATH_MEDIA=$RK_PROJECT_OUTPUT/media_out
export RK_PROJECT_PATH_SYSDRV=$RK_PROJECT_OUTPUT/sysdrv_out
export RK_PROJECT_PATH_APP=$RK_PROJECT_OUTPUT/app_out
export RK_PROJECT_PATH_MCU=$RK_PROJECT_OUTPUT/mcu_out
export RK_PROJECT_PATH_PC_TOOLS=$RK_PROJECT_PATH_SYSDRV/pc
export RK_PROJECT_OUTPUT_IMAGE=$RK_OUTPUT_ROOT/image
export RK_PROJECT_PATH_RAMDISK=$RK_PROJECT_OUTPUT/ramdisk
export RK_PROJECT_PATH_FASTBOOT=$RK_PROJECT_OUTPUT/fastboot
export RK_PROJECT_PATH_RAMDISK_TINY_ROOTFS=$RK_PROJECT_PATH_RAMDISK/tiny_rootfs
export RK_PROJECT_WIFI_CONFIG=$RK_PROJECT_OUTPUT/wifi/wpa_supplicant.conf
WIFI_CONFIG_FILE=$RK_PROJECT_WIFI_CONFIG

export PATH=$RK_PROJECT_PATH_PC_TOOLS:$PATH

export RK_PROJECT_FILE_ROOTFS_SCRIPT=$RK_PROJECT_OUTPUT/S20linkmount
export RK_PROJECT_FILE_OEM_SCRIPT=$RK_PROJECT_OUTPUT/S21appinit
export RK_PROJECT_FILE_RECOVERY_SCRIPT=$RK_PROJECT_PATH_RAMDISK_TINY_ROOTFS/etc/init.d/S15linkmount_recovery
export RK_PROJECT_FILE_RECOVERY_LUNCH_SCRIPT=$RK_PROJECT_PATH_RAMDISK_TINY_ROOTFS/etc/init.d/S99lunch_recovery
export RK_PROJECT_FILE_SYSDRV_MCU_BIN=$RK_PROJECT_PATH_MCU/rtthread.bin
export RK_PROJECT_TOOLS_MKFS_SQUASHFS=mkfs_squashfs.sh
export RK_PROJECT_TOOLS_MKFS_EXT4=mkfs_ext4.sh
export RK_PROJECT_TOOLS_MKFS_UBIFS=mkfs_ubi.sh
export RK_PROJECT_TOOLS_MKFS_JFFS2=mkfs_jffs2.sh
export RK_PROJECT_TOOLS_MKFS_ROMFS=mkfs_romfs.sh
export RK_PROJECT_TOOLS_MKFS_EROFS=mkfs_erofs.sh
export RK_PROJECT_TOOLS_MKFS_INITRAMFS=mkfs_initramfs.sh

RK_PROJECT_ROOTFS_TYPE=""
OTA_SCRIPT_PATH=$RK_PROJECT_PATH_RAMDISK
ENV_CFG_FILE=$RK_PROJECT_OUTPUT_IMAGE/.env.txt
ENV_SIZE=""
ENV_OFFSET=""
BUILDROOT_PATH=${BUILDROOT_DIR}/buildroot-${BUILDROOT_VERSION}
BUILDROOT_CONFIG_FILE=${BUILDROOT_PATH}/.config
__SHOW_ACTIVE_CONFIG
export RK_PROJECT_TOOLCHAIN_CROSS=$RK_TOOLCHAIN_CROSS
export PATH="${SDK_ROOT_DIR}/tools/linux/toolchain/${RK_PROJECT_TOOLCHAIN_CROSS}/bin":$PATH

if echo "$@" | grep -wqE "help|-h"; then
	case "${2:-}" in
	media | sysdrv | kernel | uboot | rootfs)
		echo "### Build command for [ $2 ] ###"
		"usage$2"
		;;
	*)
		usage
		;;
	esac
	exit 0
fi

if ! ${RK_PROJECT_TOOLCHAIN_CROSS}-gcc --version &>/dev/null; then
	msg_error "Not found toolchain ${RK_PROJECT_TOOLCHAIN_CROSS}-gcc for [$RK_CHIP] !!!"
	msg_info "Please run these commands to install ${RK_PROJECT_TOOLCHAIN_CROSS}-gcc"
	echo ""
	echo "    cd ${SDK_ROOT_DIR}/tools/linux/toolchain/${RK_PROJECT_TOOLCHAIN_CROSS}/"
	echo "    source env_install_toolchain.sh"
	echo ""
	exit 1
fi

case $RK_PROJECT_TOOLCHAIN_CROSS in
*-uclibc*)
	export RK_LIBC_TYPE=uclibc
	;;
*)
	export RK_LIBC_TYPE=glibc
	;;
esac
export RK_PROJECT_PACKAGE_ROOTFS_DIR=$RK_PROJECT_OUTPUT/rootfs_${RK_LIBC_TYPE}_${RK_CHIP}
export RK_PROJECT_PACKAGE_OEM_DIR=$RK_PROJECT_OUTPUT/oem
export RK_PROJECT_PACKAGE_USERDATA_DIR=$RK_PROJECT_OUTPUT/userdata
export RK_PROJECT_PATH_BOARD_BIN=$RK_PROJECT_PATH_SYSDRV/board_${RK_LIBC_TYPE}_${RK_CHIP}

command_name=""
command_arg=""
while [ $# -gt 0 ]; do
	case "$1" in
	DEBUG) export RK_BUILD_VERSION_TYPE=DEBUG ;;
	all) command_name=build_all ;;
	save)
		command_name=build_save
		command_arg="${2:-}"
		break
		;;
	allsave) command_name=build_allsave ;;
	check) command_name=build_check ;;
	clean)
		command_name=build_clean
		command_arg="${2:-}"
		break
		;;
	mcu)
		command_name=build_mcu
		command_arg="${2:-}"
		break
		;;
	firmware) command_name=build_firmware ;;
	ota) command_name=build_ota ;;
	updateimg) command_name=build_updateimg ;;
	unpackimg) command_name=build_unpack_updateimg ;;
	factory) command_name=build_factory ;;
	recovery) command_name=build_recovery ;;
	env) command_name=build_env ;;
	meta) command_name=build_meta ;;
	driver) command_name=build_driver ;;
	sysdrv) command_name=build_sysdrv ;;
	uboot) command_name=build_uboot ;;
	kernel) command_name=build_kernel ;;
	rootfs) command_name=build_rootfs ;;
	media) command_name=build_media ;;
	app) command_name=build_app ;;
	info) command_name=build_info ;;
	tool) command_name=build_tool ;;
	buildrootconfig) command_name=buildroot_config ;;
	kernelconfig) command_name=kernel_config ;;
	*) command_name=usage ;;
	esac
	shift
done

build_check

# Read-only commands must not create or migrate output directories. Build and
# clean commands ensure the board-scoped layout and compatibility symlinks.
case "${command_name:-build_allsave}" in
usage | build_check | build_info | build_save)
	;;
*)
	prepare_board_output_layout
	;;
esac

# Read-only/clean commands must not create output/image files or generated
# startup scripts via __PREPARE_BOARD_CFG. Build commands also persist the
# effective board config for direct subsystem make invocations.
case "${command_name:-build_allsave}" in
usage | build_check | build_info | build_tool | build_clean | build_save | build_ota | build_unpack_updateimg | build_factory)
	;;
*)
	__PREPARE_BOARD_CFG
	write_board_config_mk
	;;
esac

msg_info "Board: ${RK_BOARD_CONFIG_NAME} | chip: ${RK_CHIP} | boot: ${RK_BOOT_MEDIUM} | rootfs: ${LF_TARGET_ROOTFS}"
msg_info "Output directory: ${RK_PROJECT_OUTPUT_IMAGE}"

case "${command_name:-build_allsave}" in
build_save) build_save "$command_arg" ;;
build_clean) build_clean "$command_arg" ;;
build_mcu) build_mcu "$command_arg" ;;
*) "${command_name:-build_allsave}" ;;
esac
