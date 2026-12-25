################################################################################
##   Input Configuraton Overlay
################################################################################
# Board-scoped sysdrv output directory (may be preset by board.mk/build.sh).
SYSDRV_OUT_DIR ?= $(SYSDRV_DIR)/out
SYSDRV_BUILD_VERSION ?= RELEASE
ifneq ($(RK_BUILD_VERSION_TYPE),)
SYSDRV_BUILD_VERSION := $(RK_BUILD_VERSION_TYPE)
endif

ifneq ($(RK_TOOLCHAIN_CROSS),)
SYSDRV_CROSS := $(RK_TOOLCHAIN_CROSS)
endif

BOOT_MEDIUM := $(or $(RK_BOOT_MEDIUM),$(BOOT_MEDIUM))
ifeq ($(BOOT_MEDIUM),)
$(error RK_BOOT_MEDIUM is not configured; run ./build.sh config after selecting a BoardConfig)
endif

# Board configuration values are authoritative; direct make overrides remain
# available through the legacy KERNEL_/UBOOT_ variables.
KERNEL_DTS := $(or $(RK_KERNEL_DTS),$(KERNEL_DTS))
KERNEL_CFG := $(or $(RK_KERNEL_DEFCONFIG),$(KERNEL_CFG))
KERNEL_CFG_FRAGMENT := $(or $(RK_KERNEL_DEFCONFIG_FRAGMENT),$(KERNEL_CFG_FRAGMENT))
UBOOT_CFG := $(or $(RK_UBOOT_DEFCONFIG),$(UBOOT_CFG))
UBOOT_CFG_FRAGMENT := $(or $(RK_UBOOT_DEFCONFIG_FRAGMENT),$(UBOOT_CFG_FRAGMENT))
BUILDROOT_DEFCONFIG := $(or $(RK_BUILDROOT_DEFCONFIG),$(BUILDROOT_DEFCONFIG),luckfox_pico_defconfig)

ifneq ($(RK_NAND_PAGE_SIZE),)
UBOOT_NAND_PAGE_SIZE := $(shell echo $$(($(RK_NAND_PAGE_SIZE))))
endif
ifneq ($(RK_NAND_BLOCK_SIZE),)
UBOOT_NAND_BLOCK_SIZE := $(shell echo $$(($(RK_NAND_BLOCK_SIZE) / 1024)))
endif

OUTPUT_IMAGE_PATH := $(RK_PROJECT_OUTPUT_IMAGE)
OUTPUT_BOARD_BIN_PATH := $(RK_PROJECT_PATH_BOARD_BIN)
ifneq ($(OUTPUT_SYSDRV_RAMDISK_DIR),)
SYSDRV_RAMDISK_DIR := $(OUTPUT_SYSDRV_RAMDISK_DIR)
else
SYSDRV_KERNEL_INSTALL_BOOTIMG := y
endif

################################################################################
##   rootfs Select
################################################################################
ifeq ($(LF_TARGET_ROOTFS),)
$(error LF_TARGET_ROOTFS is not configured; run ./build.sh config after selecting a BoardConfig)
endif
TARGET_ROOTFS := $(LF_TARGET_ROOTFS)

ifeq ($(TARGET_ROOTFS),buildroot)
   ROOTFS_BUILD_ENV := rootfs_prepare pctools buildroot
else ifeq ($(TARGET_ROOTFS),busybox)
   # Legacy busybox rootfs, kept for the two FASTBOOT BoardConfigs.
   ROOTFS_BUILD_ENV := rootfs_prepare pctools busybox boardtools
else
   $(error Unsupported rootfs type '$(TARGET_ROOTFS)': supported values are 'buildroot' and legacy 'busybox'; the old 'custom' rootfs build path has been removed)
endif

################################################################################
##   Public Configuraton
################################################################################
include $(SYSDRV_DIR)/Makefile.param

ifeq ($(TARGET_ROOTFS),busybox)
LEGACY_ROOTFS_CLEAN_TARGETS := busybox_clean
include $(SYSDRV_DIR)/legacy/rootfs.mk
else
LEGACY_ROOTFS_CLEAN_TARGETS :=
endif

# Vendor sources stay pristine; the build applies project patches in a
# board-local hardlink worktree under <board work>/kernel_src.
KERNEL_VENDOR_DIR := $(SYSDRV_DIR)/source/kernel
KERNEL_SRC_WORK_DIR := $(SYSDRV_KERNEL_OBJS_BASE)/kernel_src
KERNEL_DIR := $(KERNEL_SRC_WORK_DIR)
KERNEL_DIR_DRV_KO ?= $(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/drv_ko
ifeq ($(ARCH),arm64)
KERNEL_DTS_ARCH_SUBDIR := arch/$(ARCH)/boot/dts/rockchip
else
KERNEL_DTS_ARCH_SUBDIR := arch/$(ARCH)/boot/dts
endif
KERNEL_DTB := $(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/$(KERNEL_DTS_ARCH_SUBDIR)/$(KERNEL_DTS:dts=dtb)

TOOLCHAIN_FILE := $(shell which $(SYSDRV_CROSS)-gcc)
TOOLCHAIN_DIR := $(shell dirname $(shell dirname $(TOOLCHAIN_FILE)))
TOOLCHAIN_RUNTIME_LIB := runtime_lib
TOOLCHAIN_RUNTIME_LIB_C := lib.tar.bz2

RKBIN_DIR := $(SYSDRV_DIR)/source/uboot/rkbin
UBOOT_VENDOR_DIR := $(SYSDRV_DIR)/source/uboot/u-boot
UBOOT_RKBIN_VENDOR_DIR := $(SYSDRV_DIR)/source/uboot/rkbin
UBOOT_WORK_ROOT := $(SYSDRV_KERNEL_OBJS_BASE)/uboot
UBOOT_DIR := $(UBOOT_WORK_ROOT)/u-boot
UBOOT_RKBIN_WORK_DIR := $(UBOOT_WORK_ROOT)/rkbin
DOWNLOAD_SRC_BIN := *_download_v*.bin
DOWNLOAD_BIN := download.bin
IDBLOCK_IMG := idblock.img
IDBLOCK_SRC_BIN := *_idblock_v*.img
UBOOT_COMPILE_MAKE := $(UBOOT_DIR)/make.sh

ifneq ($(SYSDRV_UBOOT_RKBIN_OVERLAY_INI),)
UBOOT_COMPILE_MAKE_OPTS ?= --spl-new $(SYSDRV_UBOOT_RKBIN_OVERLAY_INI)
else
UBOOT_COMPILE_MAKE_OPTS ?= --spl-new
endif

# Board-level DTS/config fragments live outside the vendor kernel/U-Boot
# trees under project/boards/<soc>/<board>/ and .../common/. Solution
# fragments live under project/solutions/<name>/kernel/.
SDK_PROJECT_DIR ?= $(abspath $(SYSDRV_DIR)/../project)
BOARD_DEFS_DIR ?= $(SDK_PROJECT_DIR)/boards
BOARD_DTB_SCRIPT ?= $(SDK_PROJECT_DIR)/scripts/build-dtb.sh
SYNC_PATCHED_SOURCE_SCRIPT ?= $(SDK_PROJECT_DIR)/scripts/sync-patched-source.sh
# Common patches are always applied; solution patches are appended after them
# in the order selected by load_solution in the active BoardConfig.
KERNEL_PATCH_DIR ?= $(SDK_PROJECT_DIR)/patches/linux/$(PROJECT_KERNEL_VERSION)
KERNEL_PATCH_DIRS ?= $(KERNEL_PATCH_DIR) $(foreach d,$(RK_SOLUTION_KERNEL_PATCH_DIRS),$(if $(filter /%,$(d)),$(d),$(SDK_PROJECT_DIR)/$(d)))
UBOOT_PATCH_DIR ?= $(SDK_PROJECT_DIR)/patches/uboot/$(PROJECT_UBOOT_VERSION)
KERNEL_PATCH_MANIFEST ?= $(SYSDRV_OUT_DIR)/kernel_patches.list
UBOOT_PATCH_MANIFEST ?= $(SYSDRV_OUT_DIR)/uboot_patches.list

KERNEL_VENDOR_DTS_DIR := $(KERNEL_VENDOR_DIR)/$(KERNEL_DTS_ARCH_SUBDIR)

KERNEL_BOARD_DTS_SEARCH := $(wildcard $(BOARD_DEFS_DIR)/*/*/dts/$(KERNEL_DTS))
KERNEL_DTS_SRC ?= $(strip $(or $(firstword $(KERNEL_BOARD_DTS_SEARCH)),$(firstword $(wildcard $(KERNEL_VENDOR_DTS_DIR)/$(KERNEL_DTS)))))

KERNEL_FRAGMENT_DIRS := $(wildcard $(BOARD_DEFS_DIR)/*/common/linux/config) $(wildcard $(BOARD_DEFS_DIR)/*/*/linux/config) $(foreach s,$(RK_SOLUTION_NAMES),$(SDK_PROJECT_DIR)/solutions/$(s)/kernel/config)
SOLUTION_DTS_FRAGMENTS := $(foreach f,$(RK_SOLUTION_DTS_FRAGMENTS),$(if $(filter /%,$(f)),$(f),$(abspath $(SDK_PROJECT_DIR)/$(f))))
$(foreach f,$(RK_SOLUTION_DTS_FRAGMENTS),$(if $(wildcard $(if $(filter /%,$(f)),$(f),$(SDK_PROJECT_DIR)/$(f))),,$(error Solution DTS fragment not found: $(f))))
KERNEL_SOURCE_OVERLAYS := $(foreach d,$(RK_KERNEL_SOURCE_OVERLAYS),$(if $(filter /%,$(d)),$(d),$(abspath $(SDK_PROJECT_DIR)/$(d))))
$(foreach d,$(RK_KERNEL_SOURCE_OVERLAYS),$(if $(wildcard $(if $(filter /%,$(d)),$(d),$(SDK_PROJECT_DIR)/$(d))),,$(error Kernel source overlay not found: $(d))))
SOLUTION_KERNEL_SOURCE_OVERLAYS := $(foreach d,$(RK_SOLUTION_KERNEL_SOURCE_OVERLAYS),$(if $(filter /%,$(d)),$(d),$(abspath $(SDK_PROJECT_DIR)/$(d))))
$(foreach d,$(RK_SOLUTION_KERNEL_SOURCE_OVERLAYS),$(if $(wildcard $(if $(filter /%,$(d)),$(d),$(SDK_PROJECT_DIR)/$(d))),,$(error Solution kernel source overlay not found: $(d))))
ALL_KERNEL_SOURCE_OVERLAYS := $(KERNEL_SOURCE_OVERLAYS) $(SOLUTION_KERNEL_SOURCE_OVERLAYS)
UBOOT_DEFCONFIG_DIRS := $(wildcard $(BOARD_DEFS_DIR)/*/common/uboot/defconfigs) $(wildcard $(BOARD_DEFS_DIR)/*/*/uboot/defconfigs)
UBOOT_FRAGMENT_DIRS := $(wildcard $(BOARD_DEFS_DIR)/*/common/uboot/config) $(wildcard $(BOARD_DEFS_DIR)/*/*/uboot/config)
UBOOT_DTS_DIRS := $(wildcard $(BOARD_DEFS_DIR)/*/common/uboot/dts) $(wildcard $(BOARD_DEFS_DIR)/*/*/uboot/dts)

define find_board_file
$(firstword $(foreach dir,$(2),$(wildcard $(dir)/$(1))))
endef

define resolve_board_config_file
$(strip $(or $(wildcard $(1)),$(wildcard $(SDK_PROJECT_DIR)/$(1)),$(call find_board_file,$(1),$(2)),$(firstword $(wildcard $(3)/$(1)))))
endef

KERNEL_CFG_FRAGMENT_PATHS := $(foreach f,$(KERNEL_CFG_FRAGMENT),$(call resolve_board_config_file,$(f),$(KERNEL_FRAGMENT_DIRS),$(KERNEL_VENDOR_DIR)/arch/$(ARCH)/configs))
$(foreach f,$(KERNEL_CFG_FRAGMENT),$(if $(call resolve_board_config_file,$(f),$(KERNEL_FRAGMENT_DIRS),$(KERNEL_VENDOR_DIR)/arch/$(ARCH)/configs),,$(error Kernel config fragment not found: $(f))))

UBOOT_CFG_SRC ?= $(strip $(call resolve_board_config_file,$(UBOOT_CFG),$(UBOOT_DEFCONFIG_DIRS),$(UBOOT_VENDOR_DIR)/configs))
UBOOT_CFG_FRAGMENT_PATHS := $(foreach f,$(UBOOT_CFG_FRAGMENT),$(call resolve_board_config_file,$(f),$(UBOOT_FRAGMENT_DIRS),$(UBOOT_VENDOR_DIR)/configs))
$(foreach f,$(UBOOT_CFG_FRAGMENT),$(if $(call resolve_board_config_file,$(f),$(UBOOT_FRAGMENT_DIRS),$(UBOOT_VENDOR_DIR)/configs),,$(error U-Boot config fragment not found: $(f))))

ifeq ($(SYSDRV_BUILD_RECOVERY),y)
BUSYBOX_CFG := config_tiny_arm
endif
BUSYBOX_CFG ?= config_normal
BUSYBOX_VER ?= busybox-1.27.2
BUSYBOX_DIR := $(SYSDRV_DIR)/source/busybox
SYSDRV_BUSYBOX_OBJS_OUTPUT_DIR ?= $(BUSYBOX_DIR)/objs_$(BUSYBOX_CFG)

BUILDROOT_CFG ?= config_normal
BUILDROOT_VER ?= buildroot-$(BUILDROOT_VERSION)
BUILDROOT_DIR ?= $(SYSDRV_DIR)/source/buildroot
BUILDROOT_EXTERNAL ?= $(abspath $(SYSDRV_DIR)/../project/buildroot)
BUILDROOT_FRAGMENT_SCRIPT ?= $(SDK_PROJECT_DIR)/scripts/merge-buildroot-fragments.sh
BUILDROOT_ALL_FRAGMENTS := $(RK_BUILDROOT_FRAGMENTS) $(RK_SOLUTION_BUILDROOT_FRAGMENTS)
BUILDROOT_FRAGMENT_PATHS := $(foreach f,$(BUILDROOT_ALL_FRAGMENTS),$(if $(filter /%,$(f)),$(f),$(abspath $(SDK_PROJECT_DIR)/$(f))))
$(foreach f,$(RK_BUILDROOT_FRAGMENTS),$(if $(wildcard $(if $(filter /%,$(f)),$(f),$(SDK_PROJECT_DIR)/$(f))),,$(error Buildroot fragment not found: $(f))))
$(foreach f,$(RK_SOLUTION_BUILDROOT_FRAGMENTS),$(if $(wildcard $(if $(filter /%,$(f)),$(f),$(SDK_PROJECT_DIR)/$(f))),,$(error Solution Buildroot fragment not found: $(f))))

export OUT_BOARD:=board_$(SYSDRV_LIB_TYPE)_$(CHIP)
export OUT_IMAGE:=image_$(SYSDRV_LIB_TYPE)_$(CHIP)
export OUT_ROOTFS:=rootfs_$(SYSDRV_LIB_TYPE)_$(CHIP)

SYSDRV_DIR_OUT_IMAGE := $(SYSDRV_OUT_DIR)/$(OUT_IMAGE)
SYSDRV_DIR_OUT_BOARD := $(SYSDRV_OUT_DIR)/bin/$(OUT_BOARD)
SYSDRV_DIR_OUT_PC := $(SYSDRV_OUT_DIR)/bin/pc
SYSDRV_DIR_OUT_ROOTFS ?= $(SYSDRV_OUT_DIR)/$(OUT_ROOTFS)

SYSDRV_KERNEL_MOD_PATH := $(SYSDRV_OUT_DIR)/kernel_drv_ko
SYSDRV_RAMDISK_DIR ?= $(SYSDRV_DIR_OUT_BOARD)

export SYSDRV_DIR_OUT_PC
export SYSDRV_DIR_OUT_BOARD
export SYSDRV_DIR_OUT_ROOTFS

export SYSDRV_KERNEL_MOD_PATH

