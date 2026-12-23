#!/bin/bash
# Fastboot / Thunder Boot product solution.
#
# Owns the complete fastboot stack deltas on top of the common BSP:
#   - Thunder Boot kernel defconfig/fragments and recovery fragments
#   - fastboot DTS variant, U-Boot defconfig, MCU/meta configuration
#   - rootfs overlay, pre-OEM/post-build hooks
#   - FIT image templates and medium-specific partition tables

export RK_BUILD_APP_TO_OEM_PARTITION=n
export RK_ENABLE_FASTBOOT=y
export RK_ENABLE_RNDIS=y
export RK_TINY_META=n
export RK_UBOOT_RKBIN_MCU_CFG=rv1106_evb-SC3338-ADC
export RK_KERNEL_DEFCONFIG=luckfox_rv1106_linux_tb_defconfig
export RK_KERNEL_DTS="${RK_KERNEL_DTS%.dts}-fastboot.dts"
export RK_BOOTARGS_CMA_SIZE="${RK_FASTBOOT_CMA_SIZE:-32M}"
unset RK_CAMERA_SENSOR_CAC_BIN
unset RK_ENABLE_WIFI_CHIP
export RK_CAMERA_SENSOR_IQFILES=sc3338_FKO1_30IRC-F16.bin

solution_add_rootfs_overlay "rootfs/overlay"
solution_set_pre_build_oem_script "rootfs/scripts/pre-oem.sh"
export RK_RECOVERY_KERNEL_DEFCONFIG_FRAGMENT="$(solution_project_relpath "kernel/config/rv1106-tb.config") $(solution_project_relpath "kernel/config/rv1106-recovery.config")"

case "$RK_BOOT_MEDIUM" in
emmc)
	unset RK_META_SIZE
	export RK_META_PARAM='  --rk_cam_mirror_flip=0  --rk_cam_fps=25  --rk_cam_hdr=0  --rk_led_value=20  --rk_night_mode=0 '
	solution_add_kernel_fragment "kernel/config/luckfox_rv1106-tb.config"
	solution_add_kernel_fragment "kernel/config/rv1106-smart-door.config"
	solution_add_kernel_fragment "kernel/config/rv1106-rndis.config"
	solution_set_post_build_script "rootfs/scripts/post-build-emmc.sh"
	export RK_UBOOT_DEFCONFIG=luckfox_rv1106_uboot_emmc_tb_defconfig
	solution_set_partition_table "boot userdata" \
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
	solution_add_kernel_fragment "kernel/config/luckfox_rv1106-tb.config"
	solution_add_kernel_fragment "kernel/config/rv1106-smart-door.config"
	solution_add_kernel_fragment "kernel/config/rv1106-nand.config"
	solution_set_post_build_script "rootfs/scripts/post-build-spi_nand.sh"
	export RK_UBOOT_DEFCONFIG=luckfox_rv1106_spi_nand_tb_defconfig
	solution_set_partition_table "boot userdata" \
		env:256K:raw \
		idblock:1M@256K:raw \
		uboot:512K:raw \
		meta:2M:raw \
		boot:32M:erofs:IGNORE \
		userdata:20M:ubifs:/userdata
	;;
*)
	echo "config_model: fastboot solution does not support boot medium '$RK_BOOT_MEDIUM'" >&2
	return 1
	;;
esac
