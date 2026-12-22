#!/bin/bash
# Layered board configuration. Hardware facts live in project/boards/,
# reusable profiles in project/profiles/, solutions in project/solutions/;
# this file is composition only.
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../scripts/lib/config_model.sh"
load_board_config_model rv1106/luckfox-pico-pi emmc buildroot sbc config_overlay base_overlay bt ppp_sim7600g wifi w_defconfig
