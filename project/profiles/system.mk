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
		export RK_BUILD_APP_TO_OEM_PARTITION=y
		export RK_PRE_BUILD_OEM_SCRIPT=luckfox-buildroot-oem-pre.sh
		;;
	fastboot)
		export RK_BUILD_APP_TO_OEM_PARTITION=n
		export RK_ENABLE_FASTBOOT=y
		export RK_ENABLE_RNDIS=y
		export RK_META_SIZE=393216
		export RK_TINY_META=n
		export RK_UBOOT_RKBIN_MCU_CFG=rv1106_evb-SC3338-ADC
		export RK_KERNEL_DEFCONFIG=luckfox_rv1106_linux_tb_defconfig
		export RK_RECOVERY_KERNEL_DEFCONFIG_FRAGMENT="rv1106-tb.config rv1106-recovery.config"
		export RK_POST_OVERLAY=overlay-luckfox-fastboot
		export RK_PRE_BUILD_OEM_SCRIPT=luckfox-rv1106-tb-pre-oem.sh
		;;
	*)
		echo "config_model: unknown product profile '$1'" >&2
		return 1
		;;
	esac
}
