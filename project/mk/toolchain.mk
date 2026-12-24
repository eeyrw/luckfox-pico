# Canonical mapping from Rockchip cross-toolchain prefix to libc, kernel arch
# and target compiler flags. Callers set TOOLCHAIN_PREFIX, then include this
# file and consume TOOLCHAIN_{LIB_TYPE,ARCH,CFLAGS}.
#
# Keep this as the single source of truth: sysdrv, media and app previously
# duplicated this table and the app table had already drifted (missing
# -march=armv7-a).

TOOLCHAIN_SUPPORTED_PREFIXES := \
	arm-rockchip830-linux-uclibcgnueabihf \
	arm-rockchip1050-linux-uclibcgnueabihf \
	arm-rockchip830-linux-gnueabihf \
	aarch64-rockchip1031-linux-gnu

TOOLCHAIN_LIB_TYPE :=
TOOLCHAIN_ARCH :=
TOOLCHAIN_CFLAGS :=

ifeq ($(TOOLCHAIN_PREFIX),arm-rockchip830-linux-uclibcgnueabihf)
TOOLCHAIN_LIB_TYPE := uclibc
TOOLCHAIN_ARCH := arm
TOOLCHAIN_CFLAGS := -march=armv7-a -mfpu=neon -mfloat-abi=hard
endif

ifeq ($(TOOLCHAIN_PREFIX),arm-rockchip1050-linux-uclibcgnueabihf)
TOOLCHAIN_LIB_TYPE := uclibc
TOOLCHAIN_ARCH := arm
TOOLCHAIN_CFLAGS := -march=armv7-a -mfpu=neon -mfloat-abi=hard
endif

ifeq ($(TOOLCHAIN_PREFIX),arm-rockchip830-linux-gnueabihf)
TOOLCHAIN_LIB_TYPE := glibc
TOOLCHAIN_ARCH := arm
TOOLCHAIN_CFLAGS := -march=armv7-a -mfpu=neon -mfloat-abi=hard
endif

ifeq ($(TOOLCHAIN_PREFIX),aarch64-rockchip1031-linux-gnu)
TOOLCHAIN_LIB_TYPE := glibc
TOOLCHAIN_ARCH := arm64
TOOLCHAIN_CFLAGS := -mtune=cortex-a76.cortex-a55
endif
