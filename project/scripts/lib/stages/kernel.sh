# shellcheck shell=bash
# Kernel, modules and optional recovery stage.
# Sourced by project/build.sh.

function __build_kernel_dtb_only() {
	local kernel_build_options kernel_output_dir
	if [ -n "${RK_SOLUTION_KERNEL_OUTPUT_DIR:-}" ]; then
		kernel_output_dir="$RK_PROJECT_PATH_FASTBOOT"
		kernel_build_options="OUTPUT_SYSDRV_RAMDISK_DIR=$kernel_output_dir"
		mkdir -p "$kernel_output_dir"
	fi
	make kernel_dtb -C "${SDK_SYSDRV_DIR}" \
		$kernel_build_options \
		KERNEL_DTS="${RK_KERNEL_DTS}" \
		KERNEL_CFG="${RK_KERNEL_DEFCONFIG}" \
		"KERNEL_CFG_FRAGMENT=${RK_KERNEL_DEFCONFIG_FRAGMENT}"
}

function build_kernel() {
	check_config RK_KERNEL_DTS RK_KERNEL_DEFCONFIG || return 0

	echo "============Start building kernel============"
	echo "TARGET_ARCH          =$RK_ARCH"
	echo "TARGET_KERNEL_CONFIG =$RK_KERNEL_DEFCONFIG"
	echo "TARGET_KERNEL_DTS    =$RK_KERNEL_DTS"
	echo "TARGET_KERNEL_CONFIG_FRAGMENT =$RK_KERNEL_DEFCONFIG_FRAGMENT"
	echo "=========================================="

	if kernel_image_stamp_is_current &&
		[ -f "$(kernel_image_artifact)" ]; then
		msg_info "Kernel image inputs unchanged; rebuilding DTB/boot.img only"
		__build_kernel_dtb_only
		finish_build
		return 0
	fi

	local kernel_build_options kernel_output_dir
	if [ -n "${RK_SOLUTION_KERNEL_OUTPUT_DIR:-}" ]; then
		kernel_output_dir="$RK_PROJECT_PATH_FASTBOOT"
		kernel_build_options="OUTPUT_SYSDRV_RAMDISK_DIR=$kernel_output_dir"
		mkdir -p "$kernel_output_dir"
	fi
	make kernel -C ${SDK_SYSDRV_DIR} \
		$kernel_build_options \
		KERNEL_DTS=${RK_KERNEL_DTS} \
		KERNEL_CFG=${RK_KERNEL_DEFCONFIG} \
		"KERNEL_CFG_FRAGMENT=${RK_KERNEL_DEFCONFIG_FRAGMENT}"

	finish_build
}
function build_dtb() {
	check_config RK_KERNEL_DTS RK_KERNEL_DEFCONFIG || return 0

	echo "============Rebuilding kernel DTB and boot image============"
	echo "TARGET_ARCH          =$RK_ARCH"
	echo "TARGET_KERNEL_DTS    =$RK_KERNEL_DTS"
	echo "=========================================="

	check_kernel_image_stamp || exit 1
	__build_kernel_dtb_only

	msg_info "boot.img updated; run ./build.sh firmware to repackage update.img"
	finish_build
}
function build_modules() {
	echo "============Start building kernel modules============"

	mkdir -p "${RK_PROJECT_OUTPUT_IMAGE}"
	make -j"${RK_JOBS:-1}" -C "${SDK_SYSDRV_DIR}" drv

	finish_build
}
function build_driver() {
	build_kernel
	build_modules
}
function build_recovery() {
	check_config RK_ENABLE_RECOVERY || return 0

	local kernel_image
	local kernel_dtb_file="$RK_PROJECT_PATH_RAMDISK/${RK_KERNEL_DTS/%.dts/.dtb}"
	local ota_script="$OTA_SCRIPT_PATH/RK_OTA_update.sh"
	local erase_misc_script="$RK_PROJECT_PATH_RAMDISK_TINY_ROOTFS/usr/bin/RK_OTA_erase_misc.sh"
	local ramdisk_file="rootfs.cpio"
	local tiny_rootfs_build="$SYSDRV_OUT_DIR/tiny_rootfs_recovery"

	mkdir -p "$tiny_rootfs_build" "$RK_PROJECT_PATH_RAMDISK"

	if [ -z "$RK_RECOVERY_KERNEL_DEFCONFIG_FRAGMENT" ]; then
		msg_error "Please define RK_RECOVERY_KERNEL_DEFCONFIG_FRAGMENT on BoardConfig"
		exit 1
	fi

	# build recovery kernel and busybox
	make kernel -C "${SDK_SYSDRV_DIR}" \
		OUTPUT_SYSDRV_RAMDISK_DIR="$RK_PROJECT_PATH_RAMDISK" \
		SYSDRV_BUILD_RECOVERY=y \
		KERNEL_DTS="$RK_KERNEL_DTS" \
		KERNEL_CFG="$RK_KERNEL_DEFCONFIG" \
		"KERNEL_CFG_FRAGMENT=$RK_RECOVERY_KERNEL_DEFCONFIG_FRAGMENT"

	make -C "${SDK_SYSDRV_DIR}" \
		OUTPUT_SYSDRV_RAMDISK_TINY_ROOTFS_DIR="$tiny_rootfs_build" \
		SYSDRV_BUILD_RECOVERY=y \
		busybox
	stage_rootfs_tree "$tiny_rootfs_build" "$RK_PROJECT_PATH_RAMDISK_TINY_ROOTFS"

	# copy tools and recovery scripts
	ensure_pc_tools
	cp -fa "$PROJECT_TOP_DIR/scripts/RkLunch-recovery.sh" "$RK_PROJECT_PATH_RAMDISK_TINY_ROOTFS/usr/bin/RkLunch.sh"
	cp -fa "$PROJECT_TOP_DIR/scripts/boot4recovery.its" "$RK_PROJECT_PATH_RAMDISK"

	mkdir -p "$(dirname "$RK_PROJECT_FILE_RECOVERY_LUNCH_SCRIPT")"
	cp -f "$PROJECT_TEMPLATE_DIR/S99lunch_recovery.sh" "$RK_PROJECT_FILE_RECOVERY_LUNCH_SCRIPT"
	chmod a+x "$RK_PROJECT_FILE_RECOVERY_LUNCH_SCRIPT"

	mkdir -p "$(dirname "$erase_misc_script")"
	if storage_is_block; then
		cp -f "$PROJECT_TEMPLATE_DIR/erase_misc_block.sh" "$erase_misc_script"
	elif [ "$RK_BOOT_MEDIUM" = "spi_nand" -o "$RK_BOOT_MEDIUM" = "slc_nand" ]; then
		cp -f "$PROJECT_TEMPLATE_DIR/erase_misc_nand.sh" "$erase_misc_script"
	else
		msg_error "Not support storage medium type: $RK_BOOT_MEDIUM"
		finish_build
		exit 1
	fi
	chmod a+x "$erase_misc_script"

	local hook_rc=0
	run_solution_hook build-recovery \
		HOOK_FIT_OPTIONAL_PARAM="${fit_target_optional_param:-}" || hook_rc=$?
	case "$hook_rc" in
	0)
		: # solution built recovery.img
		;;
	127)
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

		ramdisk_file="rootfs.cpio"
		(
			cd "$RK_PROJECT_PATH_RAMDISK_TINY_ROOTFS"
			find . | cpio --quiet -o -H newc >"$RK_PROJECT_PATH_RAMDISK/$ramdisk_file"
		)
		gzip -n -f -9 <"$RK_PROJECT_PATH_RAMDISK/$ramdisk_file" >"$RK_PROJECT_PATH_RAMDISK/${ramdisk_file}.gz"
		ramdisk_file="${ramdisk_file}.gz"

		mkdir -p "$RK_PROJECT_OUTPUT_IMAGE"
		"$RK_PROJECT_PATH_PC_TOOLS/mk-fitimage.sh" \
			"$RK_PROJECT_PATH_RAMDISK/boot4recovery.its" \
			"$RK_PROJECT_PATH_RAMDISK/${ramdisk_file}" \
			"$kernel_image" \
			"$kernel_dtb_file" \
			"$RK_PROJECT_PATH_RAMDISK/resource.img" \
			"$RK_PROJECT_OUTPUT_IMAGE/recovery.img" \
			"$RK_ARCH" \
			"${fit_target_optional_param:-}"
		;;
	*)
		msg_error "build-recovery solution hook failed ($hook_rc)"
		exit "$hook_rc"
		;;
	esac

	__RELEASE_FILESYSTEM_FILES "$RK_PROJECT_PATH_RAMDISK_TINY_ROOTFS"

	# generate OTA update script
	mkdir -p "$(dirname "$ota_script")"
	if storage_is_block; then
		cp -f "$PROJECT_TEMPLATE_DIR/ota_update_block.sh" "$ota_script"
	elif [ "$RK_BOOT_MEDIUM" = "spi_nand" -o "$RK_BOOT_MEDIUM" = "slc_nand" ]; then
		cp -f "$PROJECT_TEMPLATE_DIR/ota_update_nand.sh" "$ota_script"
	else
		msg_error "Not support storage medium type: $RK_BOOT_MEDIUM"
		finish_build
		exit 1
	fi
	chmod a+x "$ota_script"

	finish_build
}
