
# Board-specific kernel/U-Boot/partition choices come exclusively from the
# generated board.mk (BoardConfig -> profiles). Only the vendor chip/toolchain
# fallback remains for standalone `make -C sysdrv` invocations.
CONFIG_SYSDRV_CHIP ?= rv1106
CONFIG_SYSDRV_CROSS ?= arm-rockchip830-linux-uclibcgnueabihf
