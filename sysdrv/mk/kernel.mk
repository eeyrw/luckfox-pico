##########################################################################################
#	build kernel
##########################################################################################
kernel_prepare_src:
	@$(SYNC_PATCHED_SOURCE_SCRIPT) kernel "$(KERNEL_VENDOR_DIR)" "$(KERNEL_DIR)" \
		"$(KERNEL_PATCH_DIRS)" "$(KERNEL_PATCH_MANIFEST)" "$(ALL_KERNEL_SOURCE_OVERLAYS)"

kernel_menuconfig: kernel_prepare_src
	cp "$(KERNEL_DIR)/arch/$(ARCH)/configs/$(KERNEL_CFG)" "$(KERNEL_DIR)/.config"
	$(MAKE) -C $(KERNEL_DIR) ARCH=$(ARCH) menuconfig
	$(MAKE) -C $(KERNEL_DIR) ARCH=$(ARCH) savedefconfig

kernel_savedefconfig: kernel_prepare_src
	cp "$(KERNEL_DIR)/defconfig" "$(KERNEL_DIR)/arch/$(ARCH)/configs/$(KERNEL_CFG)"
	@if [ "$(KERNEL_DIR)" != "$(KERNEL_VENDOR_DIR)" ] && [ -f "$(KERNEL_DIR)/arch/$(ARCH)/configs/$(KERNEL_CFG)" ]; then \
		cp -fv "$(KERNEL_DIR)/arch/$(ARCH)/configs/$(KERNEL_CFG)" \
			"$(KERNEL_VENDOR_DIR)/arch/$(ARCH)/configs/$(KERNEL_CFG)"; \
	fi

# Kernel boot image names are architecture-specific; keep the build targets
# and staged file list in one place.
ifeq ($(ARCH),arm)
KERNEL_BUILD_IMAGE_TARGETS := zImage Image.gz
KERNEL_EXTRA_IMAGE_FILES := $(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/arch/$(ARCH)/boot/zImage
else
KERNEL_BUILD_IMAGE_TARGETS := Image Image.gz
KERNEL_EXTRA_IMAGE_FILES :=
endif

KERNEL_DTB_IMAGE_PREREQ := $(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/arch/$(ARCH)/boot/$(firstword $(KERNEL_BUILD_IMAGE_TARGETS))
KERNEL_CONFIG_STAMP := $(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/.project-config.stamp
KERNEL_CONFIG_FILES := $(KERNEL_DIR)/arch/$(ARCH)/configs/$(KERNEL_CFG) $(KERNEL_CFG_FRAGMENT_PATHS)

# Rebuild only the board DTB and repack boot.img/resource.img from the
# existing kernel image.  DTS-only edits do not need defconfig/Kbuild.
kernel_dtb:
	@test -f "$(KERNEL_DTB_IMAGE_PREREQ)" || { \
		echo "kernel_dtb: kernel image not built: $(KERNEL_DTB_IMAGE_PREREQ)" >&2; \
		echo "kernel_dtb: run './build.sh kernel' first" >&2; \
		exit 1; }
	@test -f "$(KERNEL_DTS_SRC)" || { echo "Kernel DTS not found: $(KERNEL_DTS_SRC)" >&2; exit 1; }
	@mkdir -p $(dir $(KERNEL_DTB))
	RK_SOLUTION_DTS_FRAGMENTS="$(SOLUTION_DTS_FRAGMENTS)" \
		$(BOARD_DTB_SCRIPT) kernel $(KERNEL_DIR) $(SYSDRV_KERNEL_OBJS_OUTPUT_DIR) $(ARCH) \
		$(KERNEL_DTS_SRC) $(KERNEL_DTB) || exit 1
	cd $(SYSDRV_KERNEL_OBJS_OUTPUT_DIR) && \
		srctree=$(KERNEL_DIR) objtree=$(SYSDRV_KERNEL_OBJS_OUTPUT_DIR) ARCH=$(ARCH) \
		BOOT_ITS=$(KERNEL_DIR)/boot.its \
		MKIMAGE=$(SYSDRV_DIR)/tools/pc/uboot_tools/mkimage \
		$(KERNEL_DIR)/scripts/mkimg --dtb $(KERNEL_DTS:dts=dtb) || exit 1
ifeq ($(SYSDRV_KERNEL_INSTALL_BOOTIMG),y)
	cp -fv $(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/boot.img $(SYSDRV_DIR_OUT_IMAGE)/boot.img
	$(call MAROC_COPY_PKG_TO_SYSDRV_OUTPUT, $(OUTPUT_IMAGE_PATH), $(SYSDRV_DIR_OUT_IMAGE)/boot.img)
endif
	$(call MAROC_COPY_PKG_TO_SYSDRV_OUTPUT, $(SYSDRV_RAMDISK_DIR), \
		$(KERNEL_DTB) \
		$(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/resource.img)
	cp -fv $(KERNEL_DTB) $(SYSDRV_DIR_OUT_BOARD)
	$(call MAROC_COPY_PKG_TO_SYSDRV_OUTPUT, $(OUTPUT_BOARD_BIN_PATH), \
		$(SYSDRV_DIR_OUT_BOARD)/$(KERNEL_DTS:dts=dtb))

kernel: prepare kernel_prepare_src
	@echo -e "$(C_GREEN) ==sysdrv== build kernel  $(C_NORMAL)"
	@set -e; \
	cfg_hash=$$({ printf '%s\n' '$(ARCH)' '$(KERNEL_CFG)' '$(KERNEL_CFG_FRAGMENT)'; \
		cat $(KERNEL_CONFIG_FILES); } | sha256sum | awk '{print $$1}'); \
	cfg_stamp="$(KERNEL_CONFIG_STAMP)"; \
	if [ -f "$$cfg_stamp" ] && [ -f "$(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/.config" ] && \
	   [ "$$(cat "$$cfg_stamp")" = "$$cfg_hash" ] && \
	   [ ! "$(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/.config" -nt "$$cfg_stamp" ]; then \
		echo "  KCFG    kernel config up to date"; \
	else \
		$(MAKE) O=$(SYSDRV_KERNEL_OBJS_OUTPUT_DIR) -C $(KERNEL_DIR) ARCH=$(ARCH) \
			CROSS_COMPILE=$(CROSS_COMPILE) $(KERNEL_CFG) || exit 1; \
		if [ -n "$(strip $(KERNEL_CFG_FRAGMENT_PATHS))" ]; then \
			( cd $(SYSDRV_KERNEL_OBJS_OUTPUT_DIR) && \
			  KCONFIG_CONFIG=.config $(KERNEL_DIR)/scripts/kconfig/merge_config.sh -m .config \
				$(KERNEL_CFG_FRAGMENT_PATHS) ) || exit 1; \
			$(MAKE) O=$(SYSDRV_KERNEL_OBJS_OUTPUT_DIR) -C $(KERNEL_DIR) ARCH=$(ARCH) \
				CROSS_COMPILE=$(CROSS_COMPILE) olddefconfig || exit 1; \
		fi; \
		printf '%s\n' "$$cfg_hash" > "$$cfg_stamp"; \
	fi
	$(MAKE) O=$(SYSDRV_KERNEL_OBJS_OUTPUT_DIR) -C $(KERNEL_DIR) ARCH=$(ARCH) \
		CROSS_COMPILE=$(CROSS_COMPILE) $(KERNEL_BUILD_IMAGE_TARGETS) $(RK_MAKE_JOBS_FLAG) || exit 1
	@$(MAKE) kernel_dtb
	# Start install kernel drivers
	$(call MAROC_COPY_PKG_TO_SYSDRV_OUTPUT, $(SYSDRV_RAMDISK_DIR), \
		$(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/arch/$(ARCH)/boot/Image* \
		$(KERNEL_EXTRA_IMAGE_FILES))
	cp -fv $(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/vmlinux $(SYSDRV_DIR_OUT_BOARD)
	$(call MAROC_COPY_PKG_TO_SYSDRV_OUTPUT, $(OUTPUT_BOARD_BIN_PATH), \
		$(SYSDRV_DIR_OUT_BOARD)/vmlinux)

kernel_clean:
	@if [ -d "$(KERNEL_DIR)" ]; then \
		$(MAKE) O="$(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)" -C "$(KERNEL_DIR)" \
			ARCH=$(ARCH) CROSS_COMPILE=$(CROSS_COMPILE) distclean || true; \
	fi
	@-rm -rf "$(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)"
# Remove the board-local patched source tree too so a damaged/partially
# modified worktree cannot survive clean and fail the next build.
ifneq ($(SYSDRV_BUILD_RECOVERY),y)
	@-rm -rf "$(KERNEL_DIR)" "$(SYSDRV_KERNEL_MOD_PATH)" "$(KERNEL_DIR_DRV_KO)"
endif

