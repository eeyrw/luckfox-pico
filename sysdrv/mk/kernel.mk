##########################################################################################
#	build kernel
##########################################################################################
kernel_prepare_src:
	@$(SYNC_PATCHED_SOURCE_SCRIPT) kernel "$(KERNEL_VENDOR_DIR)" "$(KERNEL_DIR)" \
		"$(KERNEL_PATCH_DIRS)" "$(KERNEL_PATCH_MANIFEST)"

kernel_menuconfig: kernel_prepare_src
	cp  $(KERNEL_DIR)/arch/arm/configs/$(KERNEL_CFG)  $(KERNEL_DIR)/.config
	$(MAKE) -C $(KERNEL_DIR) ARCH=$(ARCH) menuconfig
	$(MAKE) -C $(KERNEL_DIR) ARCH=$(ARCH) savedefconfig

kernel_savedefconfig: kernel_prepare_src
	cp  $(KERNEL_DIR)/defconfig $(KERNEL_DIR)/arch/arm/configs/$(KERNEL_CFG)
	@if [ "$(KERNEL_DIR)" != "$(KERNEL_VENDOR_DIR)" ] && [ -f "$(KERNEL_DIR)/arch/arm/configs/$(KERNEL_CFG)" ]; then \
		cp -fv "$(KERNEL_DIR)/arch/arm/configs/$(KERNEL_CFG)" \
			"$(KERNEL_VENDOR_DIR)/arch/arm/configs/$(KERNEL_CFG)"; \
	fi

kernel: prepare kernel_prepare_src
	@echo -e "$(C_GREEN) ==sysdrv== build kernel  $(C_NORMAL)"
ifeq ($(SYSDRV_DRIVER_MODULE), y)
	$(call MACRO_CHK_DRIVER_MODULE, $(SYSDRV_DIR)/drv_ko/rockit/, rockit-ko)
	$(call MACRO_CHK_DRIVER_MODULE, $(SYSDRV_DIR)/drv_ko/kmpp/, kmpp)
endif
	@rm -f $(KERNEL_DTB)
	$(MAKE) O=$(SYSDRV_KERNEL_OBJS_OUTPUT_DIR) -C $(KERNEL_DIR) ARCH=$(ARCH) \
		CROSS_COMPILE=$(CROSS_COMPILE) $(KERNEL_CFG) || exit 1
ifneq ($(strip $(KERNEL_CFG_FRAGMENT_PATHS)),)
	cd $(SYSDRV_KERNEL_OBJS_OUTPUT_DIR) && \
		KCONFIG_CONFIG=.config $(KERNEL_DIR)/scripts/kconfig/merge_config.sh -m .config \
		$(KERNEL_CFG_FRAGMENT_PATHS) && \
	$(MAKE) O=$(SYSDRV_KERNEL_OBJS_OUTPUT_DIR) -C $(KERNEL_DIR) ARCH=$(ARCH) \
		CROSS_COMPILE=$(CROSS_COMPILE) olddefconfig || exit 1
endif
	$(MAKE) O=$(SYSDRV_KERNEL_OBJS_OUTPUT_DIR) -C $(KERNEL_DIR) ARCH=$(ARCH) \
		CROSS_COMPILE=$(CROSS_COMPILE) zImage Image.gz -j$(SYSDRV_JOBS) || exit 1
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
ifeq ($(SYSDRV_DRIVER_MODULE), y)
	$(call MACRO_CLEAN_DRIVER_MODULE, rockit-ko)
	$(call MACRO_CLEAN_DRIVER_MODULE, kmpp)
endif
ifeq ($(SYSDRV_KERNEL_INSTALL_BOOTIMG),y)
	cp -fv $(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/boot.img $(SYSDRV_DIR_OUT_IMAGE)/boot.img
	$(call MAROC_COPY_PKG_TO_SYSDRV_OUTPUT, $(OUTPUT_IMAGE_PATH), $(SYSDRV_DIR_OUT_IMAGE)/boot.img)
endif
	# Start install kernel drivers
	$(call MAROC_COPY_PKG_TO_SYSDRV_OUTPUT, $(SYSDRV_RAMDISK_DIR), \
		$(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/arch/$(ARCH)/boot/Image* \
		$(KERNEL_DTB) \
		$(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/arch/$(ARCH)/boot/zImage \
		$(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/resource.img)
	cp -fv $(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)/vmlinux $(SYSDRV_DIR_OUT_BOARD)
	cp -fv $(KERNEL_DTB) $(SYSDRV_DIR_OUT_BOARD)
	$(call MAROC_COPY_PKG_TO_SYSDRV_OUTPUT, $(OUTPUT_BOARD_BIN_PATH), \
		$(SYSDRV_DIR_OUT_BOARD)/$(KERNEL_DTS:dts=dtb) $(SYSDRV_DIR_OUT_BOARD)/vmlinux)

kernel_clean:
	@if [ -d "$(KERNEL_DIR)" ]; then \
		$(MAKE) O=$(SYSDRV_KERNEL_OBJS_OUTPUT_DIR) -C $(KERNEL_DIR) \
			ARCH=$(ARCH) CROSS_COMPILE=$(CROSS_COMPILE) distclean; \
	fi
	@-rm -rf $(SYSDRV_KERNEL_OBJS_BASE)/objs_*
	@-rm -rf $(SYSDRV_KERNEL_MOD_PATH) $(KERNEL_DIR_DRV_KO)

