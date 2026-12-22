# Common SoC/toolchain defaults for this board family.
export RK_ARCH=arm
# Keep rv1106 as media/chip token for both rv1106/rv1103 boards (existing SDK behavior).
export RK_CHIP=rv1106
export RK_TOOLCHAIN_CROSS=arm-rockchip830-linux-uclibcgnueabihf
export RK_MISC=wipe_all-misc.img
