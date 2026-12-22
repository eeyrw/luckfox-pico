#!/bin/bash
# Layered board configuration. Hardware facts live in project/boards/,
# reusable profiles in project/profiles/, this file is composition + overrides.
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../scripts/lib/config_model.sh"
load_board_config_model rv1103/luckfox-pico-webbee spi_nand buildroot sbc base_overlay webbee wifibt wifi nocsi
