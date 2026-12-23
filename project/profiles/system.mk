# Rootfs and product profiles for the layered board configuration model.

load_rootfs_profile() {
	case "$1" in
	buildroot)
		export LF_TARGET_ROOTFS=buildroot
		export RK_KERNEL_DEFCONFIG=luckfox_rv1106_linux_defconfig
		export RK_UBOOT_DEFCONFIG=luckfox_rv1106_uboot_defconfig
		export RK_ENABLE_ROCKCHIP_TEST=y
		export RK_PRE_BUILD_USERDATA_SCRIPT=luckfox-userdata-pre.sh
		export RK_BUILDROOT_DEFCONFIG=luckfox_pico_defconfig
		project_add_buildroot_fragment "buildroot/configs/fragments/base-tools.config" || return 1
		;;
	busybox)
		export LF_TARGET_ROOTFS=busybox
		;;
	*)
		echo "config_model: unknown rootfs profile '$1'" >&2
		return 1
		;;
	esac
}

load_product_profile() {
	case "$1" in
	sbc)
		if [ "$RK_BOOT_MEDIUM" = "sd_card" ]; then
			unset RK_BUILD_APP_TO_OEM_PARTITION
		else
			export RK_BUILD_APP_TO_OEM_PARTITION=y
		fi
		export RK_PRE_BUILD_OEM_SCRIPT=luckfox-buildroot-oem-pre.sh
		;;
	*)
		echo "config_model: unknown product profile '$1'" >&2
		return 1
		;;
	esac
}
