#!/bin/bash
# Layered board configuration. Hardware facts live in project/boards/,
# reusable profiles in project/profiles/, this file is composition + overrides.
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../scripts/lib/config_model.sh"
load_board_config_model rv1106/luckfox-pico-ultra emmc busybox fastboot

# Target-specific overrides
export RK_BOOTARGS_CMA_SIZE=38M
unset RK_CAMERA_SENSOR_CAC_BIN
export RK_CAMERA_SENSOR_IQFILES=sc3338_FKO1_30IRC-F16.bin
unset RK_ENABLE_WIFI_CHIP
export RK_KERNEL_DEFCONFIG_FRAGMENT='luckfox_rv1106-tb.config rv1106-smart-door.config rv1106-rndis.config'
export RK_KERNEL_DTS=rv1106g-luckfox-pico-ultra-fastboot.dts
export RK_META_PARAM='  --rk_cam_mirror_flip=0  --rk_cam_fps=25  --rk_cam_hdr=0  --rk_led_value=20  --rk_night_mode=0 '
unset RK_META_SIZE
PARTITION_FS_ORDER="boot userdata"
set_partition_table \
	env:32K:raw \
	idblock:256K@32K:raw \
	uboot:256K:raw \
	meta:384K:raw \
	boot:36M:erofs:IGNORE \
	userdata:3G:ext4:/userdata
export RK_POST_BUILD_SCRIPT=luckfox-rv1106-tb-emmc-post.sh
export RK_UBOOT_DEFCONFIG=luckfox_rv1106_uboot_emmc_tb_defconfig
