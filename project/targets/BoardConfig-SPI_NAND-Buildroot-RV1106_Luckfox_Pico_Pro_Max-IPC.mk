#!/bin/bash
# Layered board configuration. Hardware facts live in project/boards/,
# reusable profiles in project/profiles/, this file is composition + overrides.
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../scripts/lib/config_model.sh"
load_board_config_model rv1106/luckfox-pico-pro-max spi_nand buildroot sbc config_overlay base_overlay wifibt wifi
append_var RK_POST_OVERLAY "overlay-luckfox-buildroot-uvc-ncm"

# Target-specific overrides
export RK_KERNEL_DEFCONFIG_FRAGMENT=rv1106-preempt-rt.config
PARTITION_FS_ORDER="rootfs oem userdata"
set_partition_table \
	env:256K:raw \
	idblock:256K@256K:raw \
	uboot:512K:raw \
	boot:4M:fit \
	oem:30M:ubifs:/oem \
	userdata:10M:ubifs:/userdata \
	rootfs:210M:ubifs:IGNORE
