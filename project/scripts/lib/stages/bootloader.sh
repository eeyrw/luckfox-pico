# shellcheck shell=bash
# Bootloader stage: U-Boot, rkbin MCU overlay and env image.
# Sourced by project/build.sh.

function __modify_file() {
	local todo_file=$1 target_file=$2 key=$3 value=$4
	mkdir -p "$RK_PROJECT_PATH_FASTBOOT"
	awk -v key="$key" -v value="$value" '
		index($0, key) == 1 { print key value; next }
		{ print }
	' "$todo_file" >"$target_file"
}
function build_uboot() {
	check_config RK_UBOOT_DEFCONFIG || return 0

	echo "============Start building uboot============"
	echo "TARGET_UBOOT_CONFIG=$RK_UBOOT_DEFCONFIG $RK_UBOOT_DEFCONFIG_FRAGMENT"
	echo "========================================="

	local uboot_rkbin_ini="" tempfile target_ini_dir
	if [ -n "${RK_UBOOT_RKBIN_INI_OVERLAY:-}" ]; then
		tempfile="$SDK_SYSDRV_DIR/source/uboot/rkbin/$RK_UBOOT_RKBIN_INI_OVERLAY"
		if [ -f "$tempfile" ]; then
			uboot_rkbin_ini=$tempfile
		fi
	fi

	target_ini_dir=$SDK_SYSDRV_DIR/source/uboot/rkbin/RKBOOT/
	if [ -n "${RK_UBOOT_RKBIN_MCU_CFG:-}" ]; then
		uboot_rkbin_ini=$RK_PROJECT_PATH_FASTBOOT/rk_uboot_rkbin_rkboot_overlay.ini
		build_mcu $RK_UBOOT_RKBIN_MCU_CFG "__MCU_CONTINUE__"
		case $RK_BOOT_MEDIUM in
		emmc)
			tempfile=$target_ini_dir/RV1106MINIALL_EMMC_TB.ini
			;;
		sd_card)
			tempfile=$target_ini_dir/RV1106MINIALL_SDMMC_TB.ini
			;;
		spi_nor)
			tempfile=$target_ini_dir/RV1106MINIALL_SPI_NOR_TB.ini
			;;
		spi_nand | slc_nand)
			tempfile=$target_ini_dir/RV1106MINIALL_SPI_NAND_TB.ini
			;;
		*)
			echo "build uboot Not support storage medium type: $RK_BOOT_MEDIUM"
			finish_build
			exit 1
			;;
		esac

		if [ -f "$RK_PROJECT_FILE_SYSDRV_MCU_BIN" ]; then
			__modify_file "$tempfile" "$uboot_rkbin_ini" "Hpmcu=" "$RK_PROJECT_FILE_SYSDRV_MCU_BIN"
		else
			msg_error "build mcu <$RK_UBOOT_RKBIN_MCU_CFG> failed"
			exit 1
		fi
	fi

	make uboot -C "$SDK_SYSDRV_DIR" UBOOT_CFG="$RK_UBOOT_DEFCONFIG" \
		"UBOOT_CFG_FRAGMENT=$RK_UBOOT_DEFCONFIG_FRAGMENT" \
		"SYSDRV_UBOOT_RKBIN_OVERLAY_INI=$uboot_rkbin_ini"

	finish_build
}
function build_mcu() {
	if [ ! -d "$SDK_SYSDRV_DIR/source/mcu" ]; then
		msg_info "Not found mcu [$SDK_SYSDRV_DIR/source/mcu], ignore"
		exit 1
	fi

	# sync gcc
	if [ ! -d "$SDK_SYSDRV_DIR/source/mcu/prebuilts/gcc" ]; then
		mkdir -p $SDK_SYSDRV_DIR/source/mcu/prebuilts/gcc/linux-x86/riscv64

		wget -P $SDK_SYSDRV_DIR/source/mcu/prebuilts/gcc/linux-x86/riscv64 \
			https://github.com/xpack-dev-tools/riscv-none-embed-gcc-xpack/releases/download/v10.2.0-1.2/xpack-riscv-none-embed-gcc-10.2.0-1.2-linux-x64.tar.gz
		if [ ! -f $SDK_SYSDRV_DIR/source/mcu/prebuilts/gcc/linux-x86/riscv64/xpack-riscv-none-embed-gcc-10.2.0-1.2-linux-x64.tar.gz ]; then
			msg_error "Download prebuilts fail!Try downloading manually from https://github.com/xpack-dev-tools/riscv-none-embed-gcc-xpack/releases/download/v10.2.0-1.2/xpack-riscv-none-embed-gcc-10.2.0-1.2-linux-x64.tar.gz"
			exit 1
		fi

		tar -xvf $SDK_SYSDRV_DIR/source/mcu/prebuilts/gcc/linux-x86/riscv64/xpack-riscv-none-embed-gcc-10.2.0-1.2-linux-x64.tar.gz \
			-C $SDK_SYSDRV_DIR/source/mcu/prebuilts/gcc/linux-x86/riscv64
	fi

	local build_opt
	build_opt=""
	if [ "$1" = "info" ]; then
		$SDK_SYSDRV_DIR/source/mcu/build.sh info
		finish_build
		exit 0
	elif [ -n "$1" ]; then
		if find $SDK_SYSDRV_DIR/source/mcu -type d -name "$1"; then
			build_opt="$1"
		fi
	fi

	$SDK_SYSDRV_DIR/source/mcu/build.sh lunch $build_opt
	$SDK_SYSDRV_DIR/source/mcu/build.sh clean
	mkdir -p $RK_PROJECT_PATH_MCU
	$SDK_SYSDRV_DIR/source/mcu/build.sh all $RK_PROJECT_PATH_MCU

	if [ "$2" = "__MCU_CONTINUE__" ]; then
		return
	else
		exit 0
	fi
}
function build_env() {
	msg_info "============Start building env============"
	msg_info "$RK_PARTITION_CMD_IN_ENV"

	# Enable building if env partition is no exist
	check_config ENV_SIZE || return 0

	local env_cfg_img
	env_cfg_img=$RK_PROJECT_OUTPUT_IMAGE/env.img

	ensure_pc_tools

	# Env layout is deterministic: partition table + sys_bootargs, plus
	# sd_parts derived from the active partition table only for SD targets.
	{
		printf '%s\n' "$RK_PARTITION_ARGS"
		printf '%s\n' "$SYS_BOOTARGS"
		if [ "$RK_BOOT_MEDIUM" = "sd_card" ]; then
			printf '%s\n' "sd_parts=mmcblk1:${RK_PARTITION_CMD_IN_ENV}"
		fi
	} >"$ENV_CFG_FILE"
	# build env.img
	"$RK_PROJECT_PATH_PC_TOOLS/mkenvimage" -s "$ENV_SIZE" -p 0x0 -o "$env_cfg_img" "$ENV_CFG_FILE"
	chmod +r "$env_cfg_img"

	finish_build
}
