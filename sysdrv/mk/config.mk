################################################################################
##   Input Configuraton Overlay
################################################################################
# Board-scoped sysdrv output directory (may be preset by board.mk/build.sh).
SYSDRV_OUT_DIR ?= $(SYSDRV_DIR)/out
# SYSDRV_BUILD_VERSION (RELEASE/DEBUG)
SYSDRV_BUILD_VERSION ?= RELEASE
ifneq ($(RK_BUILD_VERSION_TYPE),)
SYSDRV_BUILD_VERSION := $(RK_BUILD_VERSION_TYPE)
endif

ifneq ($(RK_JOBS),)
SYSDRV_JOBS := $(RK_JOBS)
endif

ifneq ($(RK_TOOLCHAIN_CROSS),)
SYSDRV_CROSS:= $(RK_TOOLCHAIN_CROSS)
endif

ifneq ($(RK_LIBC_TPYE),)
SYSDRV_LIB_TYPE := $(RK_LIBC_TPYE)
else
SYSDRV_LIB_TYPE ?= glibc
endif

ifneq ($(RK_BUILDROOT_DEFCONFIG),)
BUILDROOT_DEFCONFIG := $(RK_BUILDROOT_DEFCONFIG)
endif
ifeq ($(BUILDROOT_DEFCONFIG),)
BUILDROOT_DEFCONFIG := luckfox_pico_defconfig
endif


SYSDRV_ROOTFS_FS_TYPE ?= $(fs_type)
ifneq ($(RK_ROOTFS_FS_TYPE),)
SYSDRV_ROOTFS_FS_TYPE := $(RK_ROOTFS_FS_TYPE)
else ifneq ($(RK_ROOTFS_FS_TPYE),)
# Backward compatibility for older external board configs.
SYSDRV_ROOTFS_FS_TYPE := $(RK_ROOTFS_FS_TPYE)
endif

SYSDRV_ROOTFS_FS_COMP ?= $(fs_comp)
ifneq ($(RK_ROOTFS_FS_COMP),)
SYSDRV_ROOTFS_FS_COMP := $(RK_ROOTFS_FS_COMP)
endif

ifneq ($(RK_BOOT_MEDIUM),)
BOOT_MEDIUM := $(RK_BOOT_MEDIUM)
endif

ifeq ($(BOOT_MEDIUM),)
BOOT_MEDIUM := emmc
endif

ifneq ($(RK_KERNEL_DTS),)
KERNEL_DTS := $(RK_KERNEL_DTS)
endif
ifneq ($(RK_KERNEL_DEFCONFIG),)
KERNEL_CFG := $(RK_KERNEL_DEFCONFIG)
endif
ifneq ($(RK_KERNEL_DEFCONFIG_FRAGMENT),)
KERNEL_CFG_FRAGMENT := $(RK_KERNEL_DEFCONFIG_FRAGMENT)
endif
ifneq ($(RK_UBOOT_DEFCONFIG),)
UBOOT_CFG := $(RK_UBOOT_DEFCONFIG)
endif
ifneq ($(RK_UBOOT_DEFCONFIG_FRAGMENT),)
UBOOT_CFG_FRAGMENT := $(RK_UBOOT_DEFCONFIG_FRAGMENT)
endif

ifneq ($(RK_NAND_PAGE_SIZE),)
UBOOT_NAND_PAGE_SIZE := $(shell echo $$((RK_NAND_PAGE_SIZE)))
endif
ifneq ($(RK_NAND_BLOCK_SIZE),)
UBOOT_NAND_BLOCK_SIZE := $(shell echo $$(($(RK_NAND_BLOCK_SIZE) / 1024)))
endif

ifneq ($(RK_PROJECT_OUTPUT_IMAGE),)
OUTPUT_IMAGE_PATH := $(RK_PROJECT_OUTPUT_IMAGE)
else
OUTPUT_IMAGE_PATH :=
endif

# Installed sysdrv artifacts already live under SYSDRV_OUT_DIR; project
# packaging reads them directly instead of mirroring them to out/sysdrv_out.
ifneq ($(RK_PROJECT_PATH_BOARD_BIN),)
OUTPUT_BOARD_BIN_PATH := $(RK_PROJECT_PATH_BOARD_BIN)
else
OUTPUT_BOARD_BIN_PATH :=
endif
OUTPUT_ROOTFS_SOURCE_DIR :=
OUTPUT_ROOTFS_TOOLS_DIR :=
OUTPUT_FASTBOOT_IMAGE_PATH :=

ifneq ($(OUTPUT_SYSDRV_RAMDISK_DIR),)
SYSDRV_RAMDISK_DIR := $(OUTPUT_SYSDRV_RAMDISK_DIR)
else
SYSDRV_KERNEL_INSTALL_BOOTIMG := y
SYSDRV_KERNEL_UPDATE_DTB := y
endif

################################################################################
##   rootfs Select
################################################################################
ifeq ($(RK_BOOT_MEDIUM),emmc)
ENABLE_EMMC := YES
endif

ifneq ($(LF_TARGET_ROOTFS),)
   TARGET_ROOTFS := $(LF_TARGET_ROOTFS)
else
# Legacy default when invoked outside a generated board.mk.
#    TARGET_ROOTFS := buildroot
     TARGET_ROOTFS := busybox
endif

ifeq ($(TARGET_ROOTFS),buildroot)
   ROOTFS_BUILD_ENV := rootfs_prepare pctools buildroot boardtools drv
else ifeq ($(TARGET_ROOTFS),busybox)
   # Legacy busybox rootfs, kept for the two FASTBOOT BoardConfigs.
   ROOTFS_BUILD_ENV := rootfs_prepare pctools busybox boardtools drv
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

ifneq ($(RK_PARTITION_CMD_IN_ENV),)
CONFIG_SYSDRV_PARTITION := $(RK_PARTITION_CMD_IN_ENV)
endif

CONFIG_SYSDRV_PARTITION ?=
ROOTFS_PART_SIZE ?= $(shell $(SYSDRV_DIR)/tools/pc/toolkits/get_part_info.sh \
					PART_SIZE "$(CONFIG_SYSDRV_PARTITION)" rootfs)
ROOTFS_PART_NUM ?= $(shell $(SYSDRV_DIR)/tools/pc/toolkits/get_part_info.sh \
				   PART_NUM "$(CONFIG_SYSDRV_PARTITION)" rootfs $(BOOT_MEDIUM))
ENV_PART_SIZE ?= $(shell $(SYSDRV_DIR)/tools/pc/toolkits/get_part_info.sh \
				 PART_SIZE "$(CONFIG_SYSDRV_PARTITION)" env)
ENV_PART_OFFSET ?= $(shell $(SYSDRV_DIR)/tools/pc/toolkits/get_part_info.sh \
				   PART_OFFSET "$(CONFIG_SYSDRV_PARTITION)" env)

ifneq ($(findstring ext4 ext2 jffs2 squashfs ubifs erofs,$(RK_PROJECT_ROOTFS_TYPE)),)
ifneq ($(findstring FAIL,$(ROOTFS_PART_SIZE)),)
$(error ## ROOTFS_PART_SIZE is invalid)
endif
endif
ifneq ($(findstring FAIL,$(ENV_PART_SIZE)),)
$(warning ## ENV_PART_SIZE is invalid)
endif
ifneq ($(findstring FAIL,$(ENV_PART_OFFSET)),)
$(warning ## ENV_PART_OFFSET is invalid)
endif

ifneq ($(findstring $(BOOT_MEDIUM),spi_nand slc_nand),)
SYSDRV_ROOTFS_BUILD_TARGET := rootfs_ubi
ifeq ($(SYSDRV_ROOTFS_FS_TYPE),)
SYSDRV_ROOTFS_FS_TYPE := ubifs
endif
ifeq ($(SYSDRV_ROOTFS_FS_TYPE),ubifs)
KERNEL_CMDLINE_FRAGMENT += root=ubi0:rootfs
endif
ifneq ($(findstring $(SYSDRV_ROOTFS_FS_TYPE),squashfs erofs),)
KERNEL_CMDLINE_FRAGMENT += ubi.block=0,rootfs root=/dev/ubiblock0_0
endif
KERNEL_CMDLINE_FRAGMENT += rootfstype=$(SYSDRV_ROOTFS_FS_TYPE) \
						   ubi.mtd=$(ROOTFS_PART_NUM)
endif

ifeq ($(BOOT_MEDIUM), emmc)
SYSDRV_ROOTFS_BUILD_TARGET := rootfs_ext4
ifeq ($(SYSDRV_ROOTFS_FS_TYPE),)
SYSDRV_ROOTFS_FS_TYPE := ext4
endif
KERNEL_CMDLINE_FRAGMENT += rootfstype=$(SYSDRV_ROOTFS_FS_TYPE) \
						   root=/dev/mmcblk0p$(ROOTFS_PART_NUM)
endif

ifeq ($(BOOT_MEDIUM), sd_card)
SYSDRV_ROOTFS_BUILD_TARGET := rootfs_ext4
ifeq ($(SYSDRV_ROOTFS_FS_TYPE),)
SYSDRV_ROOTFS_FS_TYPE := ext4
endif
KERNEL_CMDLINE_FRAGMENT += rootfstype=$(SYSDRV_ROOTFS_FS_TYPE) \
						   root=/dev/mmcblk1p$(ROOTFS_PART_NUM)
endif

ifeq ($(BOOT_MEDIUM), spi_nor)
SYSDRV_ROOTFS_BUILD_TARGET := rootfs_jffs2
ifeq ($(SYSDRV_ROOTFS_FS_TYPE),)
SYSDRV_ROOTFS_FS_TYPE := jffs2
endif
KERNEL_CMDLINE_FRAGMENT += rootfstype=$(SYSDRV_ROOTFS_FS_TYPE) \
						   root=/dev/mtdblock$(ROOTFS_PART_NUM)
endif

ifneq ($(RK_KERNEL_CMDLINE_FRAGMENT),)
KERNEL_CMDLINE_FRAGMENT := $(RK_KERNEL_CMDLINE_FRAGMENT)
endif
ifeq ($(SYSDRV_ROOTFS_FS_TYPE),squashfs)
SYSDRV_ROOTFS_BUILD_TARGET := rootfs_squashfs
ifneq ($(findstring $(BOOT_MEDIUM),spi_nand slc_nand),)
SYSDRV_ROOTFS_BUILD_TARGET := rootfs_ubi
endif
endif

ifeq ($(SYSDRV_ROOTFS_FS_TYPE),initramfs)
SYSDRV_ROOTFS_BUILD_TARGET := rootfs_initramfs
endif

ifeq ($(ENABLE_RNDIS),y)
ifeq ($(CHIP),rv1106)
override KERNEL_CFG_FRAGMENT += rv1106-rndis.config
else
$(error TODO rndis for $(CHIP) ...)
endif
endif

ifeq ($(RK_ENABLE_FASTBOOT), y)
	ifneq ($(SYSDRV_BUILD_RECOVERY), y)
		ifeq ($(CHIP),rv1106)
			SYSDRV_DRIVER_MODULE := y
		endif
	endif
endif

# TODO: rename defconfig with BOOT_MEDIUM
KERNEL_CFG ?=
KERNEL_DTS ?=
# Vendor sources stay pristine; the build applies project patches in a
# board-local hardlink worktree under <board work>/kernel_src.
KERNEL_VENDOR_DIR := $(SYSDRV_DIR)/source/kernel
KERNEL_SRC_WORK_DIR := $(SYSDRV_KERNEL_OBJS_BASE)/kernel_src
KERNEL_DIR := $(KERNEL_SRC_WORK_DIR)
KERNEL_DIR_DRV_KO ?= $(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/drv_ko
KERNEL_DTB :=
ifeq ($(ARCH),arm)
KERNEL_DTB := $(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/arch/$(ARCH)/boot/dts/$(KERNEL_DTS:dts=dtb)
endif
ifeq ($(ARCH),arm64)
KERNEL_DTB := $(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/arch/$(ARCH)/boot/dts/rockchip/$(KERNEL_DTS:dts=dtb)
endif

TOOLCHAIN_FILE := $(shell which $(SYSDRV_CROSS)-gcc )
TOOLCHAIN_DIR := $(shell dirname $(shell dirname $(TOOLCHAIN_FILE)))
RUNTIMELIB_DIR = $(shell dirname $(TOOLCHAIN_DIR))/$(RUNTIME_LIB)

TOOLCHAIN_RUNTIME_LIB:=runtime_lib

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

UBOOT_CFG ?=
UBOOT_CFG_FRAGMENT ?=

# Board-level DTS/config fragments live outside the vendor kernel/U-Boot
# trees under project/boards/<soc>/<board>/ and .../common/. Solution
# fragments live under project/solutions/<name>/kernel/.
SDK_PROJECT_DIR ?= $(abspath $(SYSDRV_DIR)/../project)
BOARD_DEFS_DIR ?= $(SDK_PROJECT_DIR)/boards
BOARD_DTB_SCRIPT ?= $(SDK_PROJECT_DIR)/scripts/build-dtb.sh
SYNC_PATCHED_SOURCE_SCRIPT ?= $(SDK_PROJECT_DIR)/scripts/sync-patched-source.sh
# Common patches are always applied; solution patches are appended after them
# in the order selected by load_solution in the active BoardConfig.
KERNEL_PATCH_DIR ?= $(SDK_PROJECT_DIR)/patches/linux/5.10.160
KERNEL_PATCH_DIRS ?= $(KERNEL_PATCH_DIR) $(foreach d,$(RK_SOLUTION_KERNEL_PATCH_DIRS),$(if $(filter /%,$(d)),$(d),$(SDK_PROJECT_DIR)/$(d)))
UBOOT_PATCH_DIR ?= $(SDK_PROJECT_DIR)/patches/uboot/2017.09
KERNEL_PATCH_MANIFEST ?= $(SYSDRV_OUT_DIR)/kernel_patches.list
UBOOT_PATCH_MANIFEST ?= $(SYSDRV_OUT_DIR)/uboot_patches.list

KERNEL_BOARD_DTS_SEARCH := $(wildcard $(BOARD_DEFS_DIR)/*/*/dts/$(KERNEL_DTS))
KERNEL_DTS_SRC ?= $(strip $(or $(firstword $(KERNEL_BOARD_DTS_SEARCH)),$(firstword $(wildcard $(KERNEL_VENDOR_DIR)/arch/$(ARCH)/boot/dts/$(KERNEL_DTS)))))

KERNEL_FRAGMENT_DIRS := $(wildcard $(BOARD_DEFS_DIR)/*/common/linux/config) $(wildcard $(BOARD_DEFS_DIR)/*/*/linux/config) $(foreach s,$(RK_SOLUTION_NAMES),$(SDK_PROJECT_DIR)/solutions/$(s)/kernel/config)
SOLUTION_DTS_FRAGMENTS := $(foreach f,$(RK_SOLUTION_DTS_FRAGMENTS),$(if $(filter /%,$(f)),$(f),$(abspath $(SDK_PROJECT_DIR)/$(f))))
$(foreach f,$(RK_SOLUTION_DTS_FRAGMENTS),$(if $(wildcard $(if $(filter /%,$(f)),$(f),$(SDK_PROJECT_DIR)/$(f))),,$(error Solution DTS fragment not found: $(f))))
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
BUILDROOT_VER ?= buildroot-2025.02.21
BUILDROOT_DIR ?= $(SYSDRV_DIR)/source/buildroot
BUILDROOT_EXTERNAL ?= $(abspath $(SYSDRV_DIR)/../project/buildroot)
BUILDROOT_FRAGMENT_SCRIPT ?= $(SDK_PROJECT_DIR)/scripts/merge-buildroot-fragments.sh
BUILDROOT_FRAGMENT_PATHS := $(foreach f,$(RK_SOLUTION_BUILDROOT_FRAGMENTS),$(if $(filter /%,$(f)),$(f),$(abspath $(SDK_PROJECT_DIR)/$(f))))
$(foreach f,$(RK_SOLUTION_BUILDROOT_FRAGMENTS),$(if $(wildcard $(if $(filter /%,$(f)),$(f),$(SDK_PROJECT_DIR)/$(f))),,$(error Solution Buildroot fragment not found: $(f))))

TOOLCHAIN_RUNTIME_LIB_C:=lib.tar.bz2

EXT4_TOOL:=mkfs_ext4.sh
UBI_TOOL:=mkfs_ubi.sh
SQUASHFS_TOOL:=mkfs_squashfs.sh
JFFS2_TOOL:=mkfs_jffs2.sh
EROFS_TOOL:=mkfs_erofs.sh
INITRAMFS_TOOL:=mkfs_initramfs.sh

export OUT_BOARD:=board_$(SYSDRV_LIB_TYPE)_$(CHIP)
export OUT_IMAGE:=image_$(SYSDRV_LIB_TYPE)_$(CHIP)
export OUT_ROOTFS:=rootfs_$(SYSDRV_LIB_TYPE)_$(CHIP)

SYSDRV_DIR_OUT_IMAGE := $(SYSDRV_OUT_DIR)/$(OUT_IMAGE)
SYSDRV_DIR_OUT_BOARD := $(SYSDRV_OUT_DIR)/bin/$(OUT_BOARD)
SYSDRV_DIR_OUT_PC := $(SYSDRV_OUT_DIR)/bin/pc
SYSDRV_DIR_OUT_ROOTFS:=$(SYSDRV_OUT_DIR)/$(OUT_ROOTFS)

SYSDRV_KERNEL_MOD_PATH:=$(SYSDRV_OUT_DIR)/kernel_drv_ko
SYSDRV_ROOTFS_OUT_IMAGE := $(SYSDRV_DIR_OUT_IMAGE)/rootfs_base.img
SYSDRV_UBOOT_ENV_CFG_FILE :=$(SYSDRV_DIR_OUT_IMAGE)/.env.txt

SYSDRV_RAMDISK_DIR ?= $(SYSDRV_DIR_OUT_BOARD)

export SYSDRV_DIR_OUT_PC
export SYSDRV_DIR_OUT_BOARD
export SYSDRV_DIR_OUT_ROOTFS

export SYSDRV_KERNEL_MOD_PATH
################################################################################
##   Check Configuraton
################################################################################
ifeq ($(ROOTFS_PART_SIZE),0)
$(warning Check ROOTFS_PART_SIZE is 0 on $(CONFIG_SYSDRV_PARTITION))
# default build rootfs partition size 32MB
ROOTFS_PART_SIZE := 32*0x100000
endif

ifeq ($(SYSDRV_DRIVER_MODULE), y)
sysdrv_kernel_driver_rockit_dir :=	$(shell test -d $(SYSDRV_DIR)/drv_ko/rockit/rockit-ko && \
		echo "$(SYSDRV_DIR)/drv_ko/rockit/rockit-ko" ||\
		echo "$(SYSDRV_DIR)/drv_ko/rockit/release_rockit-ko_$(CHIP)_$(ARCH)_asm" \
		)
sysdrv_kernel_driver_kmpp_dir :=	$(shell test -d $(SYSDRV_DIR)/drv_ko/kmpp/kmpp && \
		echo "$(SYSDRV_DIR)/drv_ko/kmpp/kmpp" ||\
		echo "$(SYSDRV_DIR)/drv_ko/kmpp/release_kmpp_$(CHIP)_$(ARCH)_asm" \
		)
endif

