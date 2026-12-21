#!/bin/bash
# Shared defaults for Buildroot-based Luckfox Pico IPC board configs.

# Target rootfs
export LF_TARGET_ROOTFS=buildroot

# Buildroot defconfig is selected per board
# Kernel / U-Boot / test defaults
export RK_KERNEL_DEFCONFIG=luckfox_rv1106_linux_defconfig
export RK_UBOOT_DEFCONFIG=luckfox_rv1106_uboot_defconfig

# enable rockchip test
export RK_ENABLE_ROCKCHIP_TEST=y

# pre-userdata script is shared by all Buildroot boards
export RK_PRE_BUILD_USERDATA_SCRIPT=luckfox-userdata-pre.sh
