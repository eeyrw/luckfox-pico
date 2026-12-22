#!/bin/bash
# Layered board configuration. Hardware facts live in project/boards/,
# reusable profiles in project/profiles/, this file is composition + overrides.
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../scripts/lib/config_model.sh"
load_board_config_model rv1106/luckfox-pico-pro-max sd_card buildroot sbc config_overlay base_overlay

# Target-specific overrides
unset RK_BUILD_APP_TO_OEM_PARTITION
PARTITION_FS_ORDER="rootfs userdata oem"
set_partition_table \
	env:32K:raw \
	idblock:512K@32K:raw \
	uboot:256K:raw \
	boot:32M:fit \
	userdata:256M:ext4:/userdata \
	rootfs:-:ext4:IGNORE
