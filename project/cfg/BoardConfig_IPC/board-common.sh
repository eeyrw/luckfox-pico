#!/bin/bash
# Shared defaults for all Luckfox Pico IPC board configs.

# Target arch / chip / toolchain
export RK_ARCH=arm
export RK_CHIP=rv1106
export RK_TOOLCHAIN_CROSS=arm-rockchip830-linux-uclibcgnueabihf

# misc image
export RK_MISC=wipe_all-misc.img
