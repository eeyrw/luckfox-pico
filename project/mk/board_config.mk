# Shared loader for the generated board configuration.
#
# project/build.sh writes output/config/board.mk from the selected
# BoardConfig so sysdrv/media/app Makefiles use exactly the same effective
# configuration when invoked directly. If the file is missing, fail loudly
# instead of silently falling back to vendor defaults (e.g. rv1106/emmc evb).
ifeq ($(RK_BOARD_CONFIG_MK_LOADED),)
SDK_ROOT_DIR ?= $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/../..)
RK_BOARD_CONFIG_MK ?= $(SDK_ROOT_DIR)/output/config/board.mk
ifneq ($(wildcard $(RK_BOARD_CONFIG_MK)),)
include $(RK_BOARD_CONFIG_MK)
else ifeq ($(strip $(RK_CHIP)),)
$(error Board configuration not generated: $(RK_BOARD_CONFIG_MK) is missing. Run ./build.sh lunch and then a build command such as ./build.sh info or ./build.sh kernel first.)
endif
ifneq ($(RK_TOOLCHAIN_CROSS),)
SDK_TOOLCHAIN_BIN := $(SDK_ROOT_DIR)/tools/linux/toolchain/$(RK_TOOLCHAIN_CROSS)/bin
export PATH := $(SDK_TOOLCHAIN_BIN):$(PATH)
endif
RK_BOARD_CONFIG_MK_LOADED := 1
export RK_BOARD_CONFIG_MK_LOADED
endif
