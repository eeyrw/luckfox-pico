# shellcheck shell=bash
# Sourced by project/build.sh


function build_tool() {
	local script_dir="$PROJECT_TOP_DIR/scripts"
	test -d "${SDK_SYSDRV_DIR}" && make pctools -C "${SDK_SYSDRV_DIR}"

	[ "$LF_ENABLE_SPI_NAND_FAST_BOOT" = "y" ] && script_dir="$PROJECT_TOP_DIR/sfc_scripts"
	cp -fa "$script_dir/mk-fitimage.sh" "$script_dir/compress_tool" \
		"$script_dir/mk-tftp_sd_update.sh" "$RK_PROJECT_PATH_PC_TOOLS"
	finish_build
}


function build_app() {
	if [ "$RK_ENABLE_WIFI" = "y" ]; then
		echo "Set Wifi SSID and PASSWD"
		check_config LF_WIFI_PSK LF_WIFI_SSID || return 0
		local wifi_tmp="${WIFI_CONFIG_FILE}.tmp"
		mkdir -p "$(dirname "$WIFI_CONFIG_FILE")"
		cat >"$wifi_tmp" <<EOF
ctrl_interface=/var/run/wpa_supplicant
ap_scan=1
update_config=1

network={
	ssid="$LF_WIFI_SSID"
	psk="$LF_WIFI_PSK"
	key_mgmt=WPA-PSK
}
EOF
		chmod 600 "$wifi_tmp"
		mv -f "$wifi_tmp" "$WIFI_CONFIG_FILE"
	fi

	check_config RK_APP_TYPE || return 0

	echo "============Start building app============"
	echo "TARGET_APP_CONFIG=$RK_APP_DEFCONFIG $RK_APP_DEFCONFIG_FRAGMENT $RK_APP_TYPE"
	echo "========================================="

	build_meta --export --media_dir $RK_PROJECT_PATH_MEDIA # export meta header files
	#build_meta --export --media_dir $RK_PROJECT_PATH_MEDIA # for rtl8723bs
	test -d ${SDK_APP_DIR} && make -C ${SDK_APP_DIR}

	finish_build
}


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

	local uboot_rkbin_ini tempfile target_ini_dir
	tempfile="$SDK_SYSDRV_DIR/source/uboot/rkbin/$RK_UBOOT_RKBIN_INI_OVERLAY"
	if [ -f "$tempfile" ]; then
		uboot_rkbin_ini=$tempfile
	fi

	target_ini_dir=$SDK_SYSDRV_DIR/source/uboot/rkbin/RKBOOT/
	if [ "$RK_ENABLE_FASTBOOT" = "y" -a -n "$RK_UBOOT_RKBIN_MCU_CFG" ]; then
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

	make uboot -C ${SDK_SYSDRV_DIR} UBOOT_CFG=${RK_UBOOT_DEFCONFIG} UBOOT_CFG_FRAGMENT=${RK_UBOOT_DEFCONFIG_FRAGMENT} SYSDRV_UBOOT_RKBIN_OVERLAY_INI=$uboot_rkbin_ini

	finish_build
}


function build_meta() {
	msg_info "============Start building meta============"
	if [ -n "$RK_META_SIZE" ]; then
		if [ -d "${RK_PROJECT_TOP_DIR}/make_meta" ]; then
			__meta_param="$RK_META_PARAM $RK_CAMERA_PARAM --meta_part_size=$RK_META_SIZE"
			${RK_PROJECT_TOP_DIR}/make_meta/build_meta.sh $@ \
				--cam_iqfile ${RK_CAMERA_SENSOR_IQFILES} \
				--meta_param $__meta_param \
				--output $RK_PROJECT_OUTPUT_IMAGE \
				--rootfs_dir $RK_PROJECT_PACKAGE_ROOTFS_DIR \
				--media_dir $RK_PROJECT_PATH_MEDIA \
				--pc_tools_dir $RK_PROJECT_PATH_PC_TOOLS \
				--boot_medium $RK_BOOT_MEDIUM \
				--tiny_meta $RK_TINY_META
		fi
	fi
	finish_build
}


function build_env() {
	msg_info "============Start building env============"
	msg_info "$RK_PARTITION_CMD_IN_ENV"

	# Enable building if env partition is no exist
	check_config ENV_SIZE || return 0

	local env_cfg_img
	env_cfg_img=$RK_PROJECT_OUTPUT_IMAGE/env.img

	if [ ! -f "$RK_PROJECT_PATH_PC_TOOLS/mkenvimage" ] || [ "$LF_ENABLE_SPI_NAND_FAST_BOOT" = "y" ]; then
		build_tool
	fi

	echo "$SYS_BOOTARGS" >>$ENV_CFG_FILE
	echo "sd_parts=mmcblk0:16K@512(env),512K@32K(idblock),4M(uboot)" >>$ENV_CFG_FILE
	# build env.img
	$RK_PROJECT_PATH_PC_TOOLS/mkenvimage -s $ENV_SIZE -p 0x0 -o $env_cfg_img $ENV_CFG_FILE
	chmod +r $env_cfg_img

	finish_build
}


function build_media() {
	echo "============Start building media============"

	make -C ${SDK_MEDIA_DIR}

	finish_build
}


function build_driver() {
	echo "============Start building kernel's drivers============"

	mkdir -p ${RK_PROJECT_OUTPUT_IMAGE}
	build_kernel
	make -C ${SDK_SYSDRV_DIR} drv

	finish_build
}


function build_sysdrv() {
	echo "============Start building sysdrv============"

	mkdir -p "${RK_PROJECT_OUTPUT_IMAGE}"
	build_uboot
	build_kernel
	build_rootfs
	build_recovery
	finish_build
}


function build_kernel() {
	check_config RK_KERNEL_DTS RK_KERNEL_DEFCONFIG || return 0

	echo "============Start building kernel============"
	echo "TARGET_ARCH          =$RK_ARCH"
	echo "TARGET_KERNEL_CONFIG =$RK_KERNEL_DEFCONFIG"
	echo "TARGET_KERNEL_DTS    =$RK_KERNEL_DTS"
	echo "TARGET_KERNEL_CONFIG_FRAGMENT =$RK_KERNEL_DEFCONFIG_FRAGMENT"
	echo "=========================================="

	local kernel_build_options
	if [ "$RK_ENABLE_FASTBOOT" = "y" ]; then
		kernel_build_options="OUTPUT_SYSDRV_RAMDISK_DIR=$RK_PROJECT_PATH_FASTBOOT"
		mkdir -p $RK_PROJECT_PATH_FASTBOOT
	fi
	make kernel -C ${SDK_SYSDRV_DIR} \
		$kernel_build_options \
		KERNEL_DTS=${RK_KERNEL_DTS} \
		KERNEL_CFG=${RK_KERNEL_DEFCONFIG} \
		KERNEL_CFG_FRAGMENT=${RK_KERNEL_DEFCONFIG_FRAGMENT}

	finish_build
}


function build_rootfs() {
	check_config RK_BOOT_MEDIUM || return 0

	make rootfs -C "${SDK_SYSDRV_DIR}"
	__SHOW_ACTIVE_CONFIG

	local rootfs_tarball="$RK_PROJECT_PATH_SYSDRV/rootfs_${RK_LIBC_TPYE}_${RK_CHIP}.tar"
	local rootfs_out_dir="$RK_PROJECT_OUTPUT/rootfs_${RK_LIBC_TPYE}_${RK_CHIP}"

	mkdir -p "$RK_PROJECT_OUTPUT"
	if [ ! -f "$rootfs_tarball" ]; then
		msg_error "Not found rootfs tarball: $rootfs_tarball"
		exit 1
	fi

	rm -rf "$rootfs_out_dir"
	tar xf "$rootfs_tarball" -C "$RK_PROJECT_OUTPUT"
	msg_info "Rootfs extracted to: $rootfs_out_dir"
	msg_info "Add custom files before running firmware packaging if needed."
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


function build_recovery() {
	check_config RK_ENABLE_RECOVERY || return 0

	local kernel_image
	local kernel_dtb_file="$RK_PROJECT_PATH_RAMDISK/${RK_KERNEL_DTS/%.dts/.dtb}"
	local ota_script="$OTA_SCRIPT_PATH/RK_OTA_update.sh"
	local erase_misc_script="$RK_PROJECT_PATH_RAMDISK_TINY_ROOTFS/usr/bin/RK_OTA_erase_misc.sh"
	local ramdisk_file="rootfs.cpio"

	mkdir -p "$RK_PROJECT_PATH_RAMDISK_TINY_ROOTFS" "$RK_PROJECT_PATH_RAMDISK"

	if [ -z "$RK_RECOVERY_KERNEL_DEFCONFIG_FRAGMENT" ]; then
		msg_error "Please define RK_RECOVERY_KERNEL_DEFCONFIG_FRAGMENT on BoardConfig"
		exit 1
	fi

	# build recovery kernel and busybox
	RK_KERNEL_DEFCONFIG_FRAGMENT="${RK_RECOVERY_KERNEL_DEFCONFIG_FRAGMENT}"
	make kernel -C "${SDK_SYSDRV_DIR}" \
		OUTPUT_SYSDRV_RAMDISK_DIR="$RK_PROJECT_PATH_RAMDISK" \
		SYSDRV_BUILD_RECOVERY=y \
		KERNEL_DTS="$RK_KERNEL_DTS" \
		KERNEL_CFG="$RK_KERNEL_DEFCONFIG" \
		KERNEL_CFG_FRAGMENT="$RK_KERNEL_DEFCONFIG_FRAGMENT"

	make -C "${SDK_SYSDRV_DIR}" \
		OUTPUT_SYSDRV_RAMDISK_TINY_ROOTFS_DIR="$RK_PROJECT_PATH_RAMDISK_TINY_ROOTFS" \
		SYSDRV_BUILD_RECOVERY=y \
		busybox

	# copy tools and recovery scripts
	mkdir -p "$RK_PROJECT_PATH_PC_TOOLS"
	if [ ! -f "$RK_PROJECT_PATH_PC_TOOLS/mk-fitimage.sh" -o ! -f "$RK_PROJECT_PATH_PC_TOOLS/mkimage" ]; then
		build_tool
	fi
	cp -fa "$PROJECT_TOP_DIR/scripts/RkLunch-recovery.sh" "$RK_PROJECT_PATH_RAMDISK_TINY_ROOTFS/usr/bin/RkLunch.sh"
	cp -fa "$PROJECT_TOP_DIR/scripts/boot4recovery.its" "$RK_PROJECT_PATH_RAMDISK"

	mkdir -p "$(dirname "$RK_PROJECT_FILE_RECOVERY_LUNCH_SCRIPT")"
	cat >"$RK_PROJECT_FILE_RECOVERY_LUNCH_SCRIPT" <<'EOF'
#!/bin/sh
case $1 in
	start)
		sh /usr/bin/RkLunch.sh
		;;
	stop)
		sh /usr/bin/RkLunch-stop.sh
		;;
	*)
		exit 1
		;;
esac
EOF
	chmod a+x "$RK_PROJECT_FILE_RECOVERY_LUNCH_SCRIPT"

	mkdir -p "$(dirname "$erase_misc_script")"
	cat >"$erase_misc_script" <<'EOF'
#!/bin/sh
set -e
COMMON_DIR=`dirname $(realpath $0)`
TOP_DIR=$(realpath $COMMON_DIR/../..)
cd $TOP_DIR
echo "Erase misc partition"
EOF
	case $RK_BOOT_MEDIUM in
	emmc | spi_nor | sd_card)
		cat >>"$erase_misc_script" <<'EOF'
dd if=/dev/zero of=/dev/block/by-name/misc bs=32 count=1 seek=512
if [ $? -ne 0 ];then
	echo "Error: Erase misc partition failed."
	exit 2
fi
EOF
		;;
	spi_nand | slc_nand)
		cat >>"$erase_misc_script" <<'EOF'
flash_eraseall /dev/block/by-name/misc
if [ $? -ne 0 ];then
	echo "Error: Erase misc partition failed."
	exit 2
fi
EOF
		;;
	*)
		msg_error "Not support storage medium type: $RK_BOOT_MEDIUM"
		finish_build
		exit 1
		;;
	esac
	chmod a+x "$erase_misc_script"

	case "$RK_ARCH" in
	arm)
		kernel_image="$RK_PROJECT_PATH_RAMDISK/zImage"
		;;
	arm64)
		kernel_image="$RK_PROJECT_PATH_RAMDISK/Image"
		;;
	*)
		msg_error "No such kernel image. ($RK_ARCH)"
		;;
	esac

	if [ "$RK_ENABLE_FASTBOOT" = "y" ]; then
		ramdisk_file="recovery_erofs.img"
		case "$RK_ARCH" in
		arm)
			kernel_image="$RK_PROJECT_PATH_RAMDISK/Image.gz"
			gzip -9 -c "$RK_PROJECT_PATH_RAMDISK/Image" >"$kernel_image"
			;;
		*)
			msg_error "No such kernel image for fastboot. ($RK_ARCH)"
			exit 1
			;;
		esac
		cp -fa "$PROJECT_TOP_DIR/scripts/$RK_CHIP-boot-tb.its" "$RK_PROJECT_PATH_RAMDISK/boot4recovery.its"
		$RK_PROJECT_TOOLS_MKFS_EROFS "$RK_PROJECT_PATH_RAMDISK/tiny_rootfs" "$RK_PROJECT_PATH_RAMDISK/$ramdisk_file"
	else
		(
			cd "$RK_PROJECT_PATH_RAMDISK/tiny_rootfs"
			find . | cpio --quiet -o -H newc >"$RK_PROJECT_PATH_RAMDISK/$ramdisk_file"
		)
	fi

	cat "$RK_PROJECT_PATH_RAMDISK/$ramdisk_file" | gzip -n -f -9 >"$RK_PROJECT_PATH_RAMDISK/${ramdisk_file}.gz"
	ramdisk_file="${ramdisk_file}.gz"

	# package recovery.img
	mkdir -p "$RK_PROJECT_OUTPUT_IMAGE"
	$RK_PROJECT_PATH_PC_TOOLS/mk-fitimage.sh \
		"$RK_PROJECT_PATH_RAMDISK/boot4recovery.its" \
		"$RK_PROJECT_PATH_RAMDISK/${ramdisk_file}" \
		"$kernel_image" \
		"$kernel_dtb_file" \
		"$RK_PROJECT_PATH_RAMDISK/resource.img" \
		"$RK_PROJECT_OUTPUT_IMAGE/recovery.img" \
		"$RK_ARCH" \
		$fit_target_optional_param

	__RELEASE_FILESYSTEM_FILES "$RK_PROJECT_PATH_RAMDISK_TINY_ROOTFS"

	# generate OTA update script
	mkdir -p "$(dirname "$ota_script")"
	cat >"$ota_script" <<'EOF'
#!/bin/sh
set -e
COMMON_DIR=`dirname $(realpath $0)`
TOP_DIR=$(realpath $COMMON_DIR/../..)
cd $TOP_DIR
echo "Start to write partitions"
EOF
	case $RK_BOOT_MEDIUM in
	emmc | spi_nor | sd_card)
		cat >>"$ota_script" <<'EOF'
for image in $(ls /dev/block/by-name)
do
	if [ -f $COMMON_DIR/${image}.img ];then
		echo "Writing $image..."
		dd if=$COMMON_DIR/${image}.img of=/dev/block/by-name/$image
		if [ $? -ne 0 ];then
			echo "Error: $image write failed."
			exit 1
		fi
	fi
done
echo "Erase misc partition"
dd if=/dev/zero of=/dev/block/by-name/misc bs=32 count=1 seek=512
if [ $? -ne 0 ];then
	echo "Error: Erase misc partition failed."
	exit 2
fi
EOF
		;;
	spi_nand | slc_nand)
		cat >>"$ota_script" <<'EOF'
for image in $(ls /dev/block/by-name)
do
	if [ -f $COMMON_DIR/${image}.img ];then
		echo "Writing $image..."
		mtd_path=$(realpath /dev/block/by-name/${image})
		flash_eraseall $mtd_path
		nandwrite -p $mtd_path $COMMON_DIR/${image}.img
		if [ $? -ne 0 ];then
			echo "Error: $image write failed."
			exit 1
		fi
	fi
done
echo "Erase misc partition"
flash_eraseall /dev/block/by-name/misc
if [ $? -ne 0 ];then
	echo "Error: Erase misc partition failed."
	exit 2
fi
EOF
		;;
	*)
		msg_error "Not support storage medium type: $RK_BOOT_MEDIUM"
		finish_build
		exit 1
		;;
	esac
	chmod a+x "$ota_script"

	finish_build
}


function build_all() {
	echo "============================================"
	echo "TARGET_ARCH=$RK_ARCH"
	echo "TARGET_UBOOT_CONFIG=$RK_UBOOT_DEFCONFIG $RK_UBOOT_DEFCONFIG_FRAGMENT"
	echo "TARGET_SPL_CONFIG=$RK_SPL_DEFCONFIG"
	echo "TARGET_KERNEL_CONFIG=$RK_KERNEL_DEFCONFIG $RK_KERNEL_DEFCONFIG_FRAGMENT"
	echo "TARGET_KERNEL_DTS=$RK_KERNEL_DTS"
	echo "TARGET_RECOVERY_CONFIG=$RK_CFG_RECOVERY"
	echo "TARGET_RAMBOOT_CONFIG=$RK_CFG_RAMBOOT"
	echo "============================================"

	build_sysdrv
	build_media
	build_app
	build_firmware

	finish_build
}


function build_clean() {
	param="${1:-all}"
	msg_info "clean ${param}"
	case $param in
	uboot)
		make uboot_clean -C ${SDK_SYSDRV_DIR}
		;;
	kernel)
		make kernel_clean -C ${SDK_SYSDRV_DIR}
		;;
	rootfs)
		make rootfs_clean -C ${SDK_SYSDRV_DIR}
		rm -rf $RK_PROJECT_PACKAGE_ROOTFS_DIR
		;;
	driver)
		make drv_clean -C ${SDK_SYSDRV_DIR}
		rm -rf $RK_PROJECT_PATH_SYSDRV/kernel_drv_ko
		;;
	sysdrv)
		make distclean -C ${SDK_SYSDRV_DIR}
		rm -rf $RK_PROJECT_PATH_SYSDRV
		;;
	media)
		make distclean -C ${SDK_MEDIA_DIR}
		rm -rf $RK_PROJECT_PATH_MEDIA
		;;
	app)
		make distclean -C ${SDK_APP_DIR}
		rm -rf $RK_PROJECT_PATH_APP
		;;
	recovery)
		make kernel_clean -C ${SDK_SYSDRV_DIR} SYSDRV_BUILD_RECOVERY=y
		;;
	all)
		make distclean -C ${SDK_SYSDRV_DIR}
		make distclean -C ${SDK_MEDIA_DIR}
		make distclean -C ${SDK_APP_DIR}
		rm -rf ${RK_PROJECT_OUTPUT_IMAGE} ${RK_PROJECT_OUTPUT}
		rm -rf ${SDK_ROOT_DIR}/output ${SDK_ROOT_DIR}/config
		rm -rf ${SDK_ROOT_DIR}/sysdrv/source/kernel/out
		rm -rf ${BOARD_CONFIG}
		if [ -d ${SDK_SYSDRV_DIR}/source/buildroot ] && [ "$LF_TARGET_ROOTFS" = "buildroot" ]; then
			rm -rf ${SDK_SYSDRV_DIR}/source/buildroot
		fi
		if [ -d ${SDK_SYSDRV_DIR}/source/busybox ]; then
			rm -rf ${SDK_SYSDRV_DIR}/source/busybox
		fi
		if [ -d ${SDK_SYSDRV_DIR}/source/objs_kernel ]; then
			rm -rf ${SDK_SYSDRV_DIR}/source/objs_kernel
		fi
		;;
	*)
		msg_warn "clean [$1] not support, ignore"
		;;
	esac

	finish_build
}


# SAVE ALL UBOOT CONFIG
function _SAVE_UBOOT_CONFIG() {
	cp ${UBOOT_PATH}/configs/*luckfox* ${SDK_SYSDRV_DIR}/tools/board/uboot/
	cp ${UBOOT_PATH}/arch/arm/dts/*luckfox* ${SDK_SYSDRV_DIR}/tools/board/uboot/
}


# SAVE ALL KERNEL CONFIG
function _SAVE_KERNEL_CONFIG() {
	cp ${KERNEL_PATH}/arch/arm/configs/*luckfox* ${SDK_SYSDRV_DIR}/tools/board/kernel/
	cp ${KERNEL_PATH}/arch/arm/boot/dts/*luckfox* ${SDK_SYSDRV_DIR}/tools/board/kernel/
}


# Buildroot defconfigs live in the br2-external tree and are updated in place
# by `make savedefconfig`.
function _SAVE_BUILDROOT_CONFIG() {
	msg_info "Buildroot defconfigs are stored in: ${BUILDROOT_EXTERNAL_DIR}/configs"
}


function build_save() {
	case $1 in
	uboot)
		_SAVE_UBOOT_CONFIG
		;;
	kernel)
		_SAVE_KERNEL_CONFIG
		;;
	buildroot)
		_SAVE_BUILDROOT_CONFIG
		;;
	*)
		IMAGE_PATH=$RK_PROJECT_OUTPUT_IMAGE
		DATE=$(date +%Y%m%d.%H%M)
		local BOARD_APP_NAME BOARD_HARDWARE POWER_SOLUTION
		BOARD_APP_NAME=$(realpath "$BOARD_CONFIG")
		BOARD_HARDWARE=${BOARD_APP_NAME%-*}
		POWER_SOLUTION=${BOARD_HARDWARE%-*}
		POWER_SOLUTION=${POWER_SOLUTION##*-}
		BOARD_HARDWARE=${BOARD_HARDWARE##*-}
		BOARD_APP_NAME=${BOARD_APP_NAME##*-}
		BOARD_APP_NAME=${BOARD_APP_NAME%.mk}
		STUB_PATH="Image/${BOARD_APP_NAME}_${RK_BOOT_MEDIUM}_${POWER_SOLUTION}_${BOARD_HARDWARE}_${DATE}_RELEASE_TEST"
		STUB_PATH="$(echo $STUB_PATH | tr '[:lower:]' '[:upper:]')"
		export STUB_PATH=$SDK_ROOT_DIR/$STUB_PATH
		export STUB_PATCH_PATH=$STUB_PATH/PATCHES
		export STUB_PARENT_PATH="$SDK_ROOT_DIR"/IMAGE
		STUB_DEBUG_FILES_PATH="$STUB_PATH/DEBUG_FILES"
		mkdir -p $STUB_PATH $STUB_PATCH_PATH

		mkdir -p $STUB_PATH/IMAGES/
		test -d $IMAGE_PATH &&
			(cp $IMAGE_PATH/* $STUB_PATH/IMAGES/ || msg_warn "Not found images... ignore")

		mkdir -p $STUB_DEBUG_FILES_PATH/kernel
		test -f $RK_PROJECT_PATH_BOARD_BIN/vmlinux && cd $RK_PROJECT_PATH_BOARD_BIN/ &&
			tar -cjf $STUB_DEBUG_FILES_PATH/kernel/vmlinux.tar.bz2 vmlinux

		test -d $RK_PROJECT_PATH_MEDIA && (cd $RK_PROJECT_PATH_MEDIA &&
			tar -cf $STUB_DEBUG_FILES_PATH/media_out.lib.tar lib || msg_warn "Not found media_out... ignore")

		test -d $RK_PROJECT_OUTPUT/app_out && cd $RK_PROJECT_OUTPUT &&
			tar -cf $STUB_DEBUG_FILES_PATH/app_out.tar app_out

		mkdir -p $STUB_DEBUG_FILES_PATH/uboot
		test -f $RK_PROJECT_PATH_BOARD_BIN/uboot.debug.tar.bz2 && cd $RK_PROJECT_PATH_BOARD_BIN/ &&
			cp -fv uboot.debug.tar.bz2 $STUB_DEBUG_FILES_PATH/uboot

		#Save build command info
		echo "BUILD-ID: $(hostname):$(whoami)" >>$STUB_PATH/build_info.txt
		build_info >>$STUB_PATH/build_info.txt
		echo "save to $STUB_PATH"

		;;
	esac

	finish_build
}


function build_allsave() {
	# rm -rf ${RK_PROJECT_OUTPUT_IMAGE} ${RK_PROJECT_OUTPUT}
	build_all
	build_save

	build_check_power_domain

	finish_build
}

