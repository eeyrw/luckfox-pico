#!/bin/bash
# Layered board configuration. Hardware facts live in project/boards/,
# reusable profiles in project/profiles/, this file is composition + overrides.
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../scripts/lib/config_model.sh"
load_board_config_model rv1106/luckfox-pico-pro-max spi_nand busybox fastboot

# Target-specific overrides
export LF_ENABLE_SPI_NAND_FAST_BOOT=y
export RK_BOOTARGS_CMA_SIZE=32M
unset RK_CAMERA_SENSOR_CAC_BIN
export RK_CAMERA_SENSOR_IQFILES=sc3338_FKO1_30IRC-F16.bin
export RK_KERNEL_DEFCONFIG_FRAGMENT='luckfox_rv1106-tb.config rv1106-smart-door.config rv1106-nand.config'
export RK_KERNEL_DTS=rv1106g-luckfox-pico-pro-max-fastboot.dts
PARTITION_FS_ORDER="boot userdata"
set_partition_table \
	env:256K:raw \
	idblock:1M@256K:raw \
	uboot:512K:raw \
	meta:2M:raw \
	boot:32M:erofs:IGNORE \
	userdata:20M:ubifs:/userdata
export RK_POST_BUILD_SCRIPT=luckfox-rv1106-tb-spi_nand-post.sh
export RK_UBOOT_DEFCONFIG=luckfox_rv1106_spi_nand_tb_defconfig
