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
BOARD_CONFIG=$SDK_ROOT_DIR/.BoardConfig.mk
TARGET_PRODUCT_DIR=${PROJECT_TOP_DIR}/targets
GLOBAL_ROOT_FILESYSTEM_NAME=rootfs
GLOBAL_OEM_NAME=oem
GLOBAL_FS_TYPE_SUFFIX=_fs_type
GLOBAL_INITRAMFS_BOOT_NAME=""
GLOBAL_PARTITIONS=""
GLOBAL_SDK_VERSION=""
# Keep component versions in one shared file (also included by Makefiles).
source "${PROJECT_TOP_DIR}/mk/versions.mk"
BUILDROOT_EXTERNAL_DIR=${PROJECT_TOP_DIR}/buildroot
KERNEL_PATH=${SDK_SYSDRV_DIR}/source/kernel
UBOOT_PATH=${SDK_SYSDRV_DIR}/source/uboot/u-boot

source "${PROJECT_TOP_DIR}/scripts/lib/common.sh"
# Capture an explicit caller override before unset_board_config clears RK_*.
_RK_JOBS_OVERRIDE="${RK_JOBS:-}"
unset_board_config
source "${SDK_SYSDRV_DIR}/tools/pc/toolkits/partition_common.sh"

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
		"$TARGET_PRODUCT_DIR/$BOARD_CONFIG_ARG"; do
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

if [ -n "$_RK_JOBS_OVERRIDE" ]; then
	RK_JOBS="$_RK_JOBS_OVERRIDE"
else
	_online_cpus=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)
	if [[ "$_online_cpus" =~ ^[0-9]+$ ]] && [ "$_online_cpus" -gt 1 ]; then
		RK_JOBS=$((_online_cpus - 1))
	else
		RK_JOBS=1
	fi
fi
if ! [[ "$RK_JOBS" =~ ^[1-9][0-9]*$ ]]; then
	msg_error "RK_JOBS must be a positive integer: $RK_JOBS"
	exit 1
fi
export RK_JOBS
export RK_BUILD_VERSION_TYPE=RELEASE


source "${PROJECT_TOP_DIR}/scripts/lib/board.sh"
source "${PROJECT_TOP_DIR}/scripts/lib/hooks.sh"
source "${PROJECT_TOP_DIR}/scripts/lib/partitions.sh"
source "${PROJECT_TOP_DIR}/scripts/lib/rootfs.sh"
source "${PROJECT_TOP_DIR}/scripts/lib/mkimg.sh"
source "${PROJECT_TOP_DIR}/scripts/lib/package.sh"
source "${PROJECT_TOP_DIR}/scripts/lib/stages/bootloader.sh"
source "${PROJECT_TOP_DIR}/scripts/lib/stages/kernel.sh"
source "${PROJECT_TOP_DIR}/scripts/lib/stages/rootfs.sh"
source "${PROJECT_TOP_DIR}/scripts/lib/stages/payload.sh"
source "${PROJECT_TOP_DIR}/scripts/lib/stages/release.sh"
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
# Make-facing paths must stay exported: direct make invocations and generated
# board.mk consume them. Shell-internal paths stay plain shell variables and
# are passed to hooks explicitly by run_hook_script.
export RK_PROJECT_OUTPUT=$RK_BUILD_DIR/out
# Reuse the canonical derived directories instead of spelling them again.
export RK_PROJECT_PATH_MEDIA="$RK_MEDIA_OUTPUT"
RK_PROJECT_STAGE_DIR=$RK_OUTPUT_ROOT/stage
RK_PROJECT_PATH_SYSDRV="$SYSDRV_OUT_DIR"
RK_PROJECT_PATH_MCU=$RK_PROJECT_OUTPUT/mcu_out
RK_PROJECT_PATH_PC_TOOLS=$RK_PROJECT_PATH_SYSDRV/bin/pc
export RK_PROJECT_PATH_PC_TOOLS
export RK_PROJECT_OUTPUT_IMAGE=$RK_OUTPUT_ROOT/image
RK_PROJECT_PATH_RAMDISK=$RK_PROJECT_OUTPUT/ramdisk
# Solution kernel output directory is the single source for MCU/FIT hook inputs.
RK_PROJECT_PATH_FASTBOOT="$RK_PROJECT_OUTPUT/${RK_SOLUTION_KERNEL_OUTPUT_DIR:-fastboot}"
RK_PROJECT_PATH_RAMDISK_TINY_ROOTFS=$RK_PROJECT_STAGE_DIR/recovery_rootfs
RK_PROJECT_WIFI_CONFIG=$RK_PROJECT_OUTPUT/wifi/wpa_supplicant.conf
WIFI_CONFIG_FILE=$RK_PROJECT_WIFI_CONFIG

export PATH=$RK_PROJECT_PATH_PC_TOOLS:$PATH

RK_PROJECT_FILE_ROOTFS_SCRIPT=$RK_PROJECT_OUTPUT/S20linkmount
RK_PROJECT_FILE_RECOVERY_SCRIPT=$RK_PROJECT_PATH_RAMDISK_TINY_ROOTFS/etc/init.d/S15linkmount_recovery
RK_PROJECT_FILE_RECOVERY_LUNCH_SCRIPT=$RK_PROJECT_PATH_RAMDISK_TINY_ROOTFS/etc/init.d/S99lunch_recovery
RK_PROJECT_FILE_SYSDRV_MCU_BIN=$RK_PROJECT_PATH_MCU/rtthread.bin

RK_PROJECT_ROOTFS_TYPE=""
OTA_SCRIPT_PATH=$RK_PROJECT_PATH_RAMDISK
ENV_CFG_FILE=$RK_PROJECT_OUTPUT_IMAGE/.env.txt
ENV_SIZE=""
ENV_OFFSET=""
BUILDROOT_PATH=${BUILDROOT_DIR}/buildroot-${BUILDROOT_VERSION}
BUILDROOT_CONFIG_FILE=${BUILDROOT_PATH}/.config
__SHOW_ACTIVE_CONFIG
export PATH="${SDK_ROOT_DIR}/tools/linux/toolchain/${RK_TOOLCHAIN_CROSS}/bin":$PATH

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

if ! ${RK_TOOLCHAIN_CROSS}-gcc --version &>/dev/null; then
	msg_error "Not found toolchain ${RK_TOOLCHAIN_CROSS}-gcc for [$RK_CHIP] !!!"
	msg_info "Please run these commands to install ${RK_TOOLCHAIN_CROSS}-gcc"
	echo ""
	echo "    cd ${SDK_ROOT_DIR}/tools/linux/toolchain/${RK_TOOLCHAIN_CROSS}/"
	echo "    source env_install_toolchain.sh"
	echo ""
	exit 1
fi

case $RK_TOOLCHAIN_CROSS in
*-uclibc*)
	export RK_LIBC_TYPE=uclibc
	;;
*)
	export RK_LIBC_TYPE=glibc
	;;
esac
export SYSDRV_DIR_OUT_ROOTFS="$SYSDRV_OUT_DIR/rootfs_${RK_LIBC_TYPE}_${RK_CHIP}"
RK_PROJECT_PACKAGE_ROOTFS_DIR=$RK_PROJECT_STAGE_DIR/rootfs
RK_PROJECT_PACKAGE_OEM_DIR=$RK_PROJECT_STAGE_DIR/oem
RK_PROJECT_PACKAGE_USERDATA_DIR=$RK_PROJECT_STAGE_DIR/userdata
export RK_PROJECT_PATH_BOARD_BIN=$RK_PROJECT_STAGE_DIR/boot

# Command metadata: a single table replaces the separate command-name parsing
# and read-only/side-effect allowlists.
declare -A COMMAND_HANDLER=(
	[all]=build_all
	[allsave]=build_allsave
	[check]=build_check
	[clean]=build_clean
	[config]=build_prepare_config
	[driver]=build_driver
	[env]=build_env
	[factory]=build_factory
	[firmware]=build_firmware
	[info]=build_info
	[kernel]=build_kernel
	[kernelconfig]=kernel_config
	[buildrootconfig]=buildroot_config
	[mcu]=build_mcu
	[media]=build_media
	[meta]=build_meta
	[modules]=build_modules
	[ota]=build_ota
	[recovery]=build_recovery
	[rootfs]=build_rootfs
	[save]=build_save
	[sysdrv]=build_sysdrv
	[tool]=build_tool
	[uboot]=build_uboot
	[unpackimg]=build_unpack_updateimg
	[updateimg]=build_updateimg
)
declare -A COMMAND_TAKES_ARG=([save]=1 [clean]=1 [mcu]=1)
declare -A COMMAND_READONLY=([check]=1 [info]=1 [save]=1 [usage]=1)
declare -A COMMAND_SKIP_BOARD_CFG=(
	[check]=1 [info]=1 [clean]=1 [save]=1
	[ota]=1 [unpackimg]=1 [factory]=1 [usage]=1
)

command_key=""
command_name=""
command_arg=""
while [ $# -gt 0 ]; do
	case "$1" in
	DEBUG)
		export RK_BUILD_VERSION_TYPE=DEBUG
		shift
		continue
		;;
	*)
		if [ -n "${COMMAND_HANDLER[$1]:-}" ]; then
			command_key=$1
			command_name=${COMMAND_HANDLER[$1]}
			if [ -n "${COMMAND_TAKES_ARG[$1]:-}" ]; then
				command_arg="${2:-}"
				break
			fi
		else
			command_key=usage
			command_name=usage
		fi
		;;
	esac
	shift
done
command_key=${command_key:-allsave}
command_name=${command_name:-build_allsave}

if [ "$command_name" != "build_check" ]; then
	build_check
fi

# Read-only commands must not create or migrate output directories. Build and
# clean commands ensure the board-scoped layout and compatibility symlinks.
if [ -z "${COMMAND_READONLY[$command_key]:-}" ]; then
	prepare_board_output_layout
fi

# Read-only/clean commands must not create output/image files or generated
# startup scripts via __PREPARE_BOARD_CFG. Build commands also persist the
# effective board config for direct subsystem make invocations.
if [ -z "${COMMAND_SKIP_BOARD_CFG[$command_key]:-}" ]; then
	__PREPARE_BOARD_CFG
	write_board_config_mk
fi

msg_info "Board: ${RK_BOARD_CONFIG_NAME} | chip: ${RK_CHIP} | boot: ${RK_BOOT_MEDIUM} | rootfs: ${LF_TARGET_ROOTFS}"
msg_info "Output directory: ${RK_PROJECT_OUTPUT_IMAGE}"

if [ -n "${COMMAND_TAKES_ARG[$command_key]:-}" ]; then
	"$command_name" "$command_arg"
else
	"$command_name"
fi
