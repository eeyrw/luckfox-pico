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
		if [ "$RK_BOOT_MEDIUM" = "sd_card" ]; then
			unset RK_BUILD_APP_TO_OEM_PARTITION
		else
			export RK_BUILD_APP_TO_OEM_PARTITION=y
		fi
		export RK_PRE_BUILD_OEM_SCRIPT=luckfox-buildroot-oem-pre.sh
		;;
	fastboot)
		export RK_BUILD_APP_TO_OEM_PARTITION=n
		export RK_ENABLE_FASTBOOT=y
		export RK_ENABLE_RNDIS=y
		export RK_TINY_META=n
		export RK_UBOOT_RKBIN_MCU_CFG=rv1106_evb-SC3338-ADC
		export RK_KERNEL_DEFCONFIG=luckfox_rv1106_linux_tb_defconfig
		export RK_RECOVERY_KERNEL_DEFCONFIG_FRAGMENT="rv1106-tb.config rv1106-recovery.config"
		export RK_POST_OVERLAY=overlay-luckfox-fastboot
		export RK_PRE_BUILD_OEM_SCRIPT=luckfox-rv1106-tb-pre-oem.sh
		export RK_KERNEL_DTS="${RK_KERNEL_DTS%.dts}-fastboot.dts"
		export RK_BOOTARGS_CMA_SIZE="${RK_FASTBOOT_CMA_SIZE:-32M}"
		unset RK_CAMERA_SENSOR_CAC_BIN
		unset RK_ENABLE_WIFI_CHIP
		export RK_CAMERA_SENSOR_IQFILES=sc3338_FKO1_30IRC-F16.bin
		case "$RK_BOOT_MEDIUM" in
		emmc)
			unset RK_META_SIZE
			export RK_META_PARAM='  --rk_cam_mirror_flip=0  --rk_cam_fps=25  --rk_cam_hdr=0  --rk_led_value=20  --rk_night_mode=0 '
			export RK_KERNEL_DEFCONFIG_FRAGMENT='luckfox_rv1106-tb.config rv1106-smart-door.config rv1106-rndis.config'
			export RK_POST_BUILD_SCRIPT=luckfox-rv1106-tb-emmc-post.sh
			export RK_UBOOT_DEFCONFIG=luckfox_rv1106_uboot_emmc_tb_defconfig
			PARTITION_FS_ORDER="boot userdata"
			set_partition_table \
				env:32K:raw \
				idblock:256K@32K:raw \
				uboot:256K:raw \
				meta:384K:raw \
				boot:36M:erofs:IGNORE \
				userdata:3G:ext4:/userdata
			;;
		spi_nand | slc_nand)
			export RK_META_SIZE=393216
			export LF_ENABLE_SPI_NAND_FAST_BOOT=y
			export RK_KERNEL_DEFCONFIG_FRAGMENT='luckfox_rv1106-tb.config rv1106-smart-door.config rv1106-nand.config'
			export RK_POST_BUILD_SCRIPT=luckfox-rv1106-tb-spi_nand-post.sh
			export RK_UBOOT_DEFCONFIG=luckfox_rv1106_spi_nand_tb_defconfig
			PARTITION_FS_ORDER="boot userdata"
			set_partition_table \
				env:256K:raw \
				idblock:1M@256K:raw \
				uboot:512K:raw \
				meta:2M:raw \
				boot:32M:erofs:IGNORE \
				userdata:20M:ubifs:/userdata
			;;
		*)
			echo "config_model: fastboot product does not support boot medium '$RK_BOOT_MEDIUM'" >&2
			return 1
			;;
		esac
		;;
	*)
		echo "config_model: unknown product profile '$1'" >&2
		return 1
		;;
	esac
}
