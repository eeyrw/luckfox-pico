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
export RK_PARTITION_CMD_IN_ENV='32K(env),256K@32K(idblock),256K(uboot),384K(meta),36M(boot),3G(userdata)'
export RK_PARTITION_FS_TYPE_CFG=boot@IGNORE@erofs,userdata@/userdata@ext4
export RK_POST_BUILD_SCRIPT=luckfox-rv1106-tb-emmc-post.sh
export RK_UBOOT_DEFCONFIG=luckfox_rv1106_uboot_emmc_tb_defconfig
