#!/bin/bash
# Layered board configuration. Hardware facts live in project/boards/,
# reusable profiles in project/profiles/, this file is composition + overrides.
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../scripts/lib/config_model.sh"
load_board_config_model rv1106/luckfox-pico-pro-max spi_nand buildroot sbc config_overlay base_overlay wifibt wifi

# Target-specific overrides
export RK_PARTITION_CMD_IN_ENV='256K(env),256K@256K(idblock),512K(uboot),4M(boot),30M(oem),10M(userdata),210M(rootfs)'
