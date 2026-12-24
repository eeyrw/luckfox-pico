# shellcheck shell=bash
# Top-level composition, clean and release helpers.
# Sourced by project/build.sh.

function build_sysdrv() {
	echo "============Start building sysdrv============"

	mkdir -p "${RK_PROJECT_OUTPUT_IMAGE}"
	build_uboot
	build_kernel
	build_modules
	build_rootfs
	build_recovery
	finish_build
}
function build_all() {
	echo "============================================"
	echo "TARGET_ARCH=$RK_ARCH"
	echo "TARGET_UBOOT_CONFIG=$RK_UBOOT_DEFCONFIG $RK_UBOOT_DEFCONFIG_FRAGMENT"
	echo "TARGET_KERNEL_CONFIG=$RK_KERNEL_DEFCONFIG $RK_KERNEL_DEFCONFIG_FRAGMENT"
	echo "TARGET_KERNEL_DTS=$RK_KERNEL_DTS"
	echo "============================================"

	build_sysdrv
	build_media
	build_firmware

	finish_build
}
function build_clean() {
	param="${1:-all}"
	msg_info "clean ${param}"
	case $param in
	uboot)
		remove_stage_stamps uboot
		make uboot_clean -C "${SDK_SYSDRV_DIR}"
		;;
	kernel)
		remove_stage_stamps kernel driver
		make kernel_clean -C "${SDK_SYSDRV_DIR}"
		;;
	rootfs)
		remove_stage_stamps rootfs
		make rootfs_clean -C "${SDK_SYSDRV_DIR}"
		rm -rf "$RK_PROJECT_PACKAGE_ROOTFS_DIR"
		;;
	driver)
		remove_stage_stamps driver
		make drv_clean -C "${SDK_SYSDRV_DIR}"
		rm -rf "${RK_PROJECT_PATH_SYSDRV}/kernel_drv_ko"
		;;
	sysdrv)
		remove_stage_stamps uboot kernel driver rootfs sysdrv recovery
		make distclean -C "${SDK_SYSDRV_DIR}"
		rm -rf "$RK_PROJECT_PATH_SYSDRV"
		;;
	media)
		remove_stage_stamps media
		make distclean -C "${SDK_MEDIA_DIR}"
		rm -rf "$RK_PROJECT_PATH_MEDIA"
		;;
	recovery)
		remove_stage_stamps recovery
		make kernel_clean -C "${SDK_SYSDRV_DIR}" SYSDRV_BUILD_RECOVERY=y
		;;
	all)
		make distclean -C "${SDK_SYSDRV_DIR}"
		make distclean -C "${SDK_MEDIA_DIR}"
		rm -rf "${SDK_ROOT_DIR}/output" "${SDK_ROOT_DIR}/config"
		rm -f "${BOARD_CONFIG}"
		rm -rf "${SDK_SYSDRV_DIR}/source/buildroot"
		rm -rf "${SDK_SYSDRV_DIR}/source/busybox"
		;;
	*)
		msg_warn "clean [$param] not support, ignore"
		;;
	esac

	finish_build
}
function build_save() {
	case ${1:-} in
	"" | images)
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

		mkdir -p $STUB_DEBUG_FILES_PATH/uboot
		test -f $RK_PROJECT_PATH_BOARD_BIN/uboot.debug.tar.bz2 && cd $RK_PROJECT_PATH_BOARD_BIN/ &&
			cp -fv uboot.debug.tar.bz2 $STUB_DEBUG_FILES_PATH/uboot

		#Save build command info
		echo "BUILD-ID: $(hostname):$(whoami)" >>$STUB_PATH/build_info.txt
		build_info >>$STUB_PATH/build_info.txt
		echo "save to $STUB_PATH"

		;;
	*)
		msg_error "Unsupported save target '$1' (defconfigs use kernelconfig/buildrootconfig)"
		exit 1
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
