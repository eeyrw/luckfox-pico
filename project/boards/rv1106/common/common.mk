# Common SoC/toolchain defaults for the RV1106 family.
# RV1103 boards intentionally share the rv1106 media/chip token and delegate
# here from boards/rv1103/common/common.mk.
export RK_ARCH=arm
export RK_CHIP=rv1106
export RK_TOOLCHAIN_CROSS=arm-rockchip830-linux-uclibcgnueabihf
export RK_MISC=wipe_all-misc.img
