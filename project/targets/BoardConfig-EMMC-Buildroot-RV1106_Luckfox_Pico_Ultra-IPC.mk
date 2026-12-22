#!/bin/bash
# Layered board configuration. Hardware facts live in project/boards/,
# reusable profiles in project/profiles/, this file is composition + overrides.
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../scripts/lib/config_model.sh"
load_board_config_model rv1106/luckfox-pico-ultra emmc buildroot sbc config_overlay base_overlay rgb wifi

# Target-specific overrides
export RK_BUILDROOT_DEFCONFIG=luckfox_pico_w_defconfig
export RK_KERNEL_DEFCONFIG_FRAGMENT=rv1106-bt.config
