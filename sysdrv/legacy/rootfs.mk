# Legacy BusyBox rootfs targets.
# Only included when LF_TARGET_ROOTFS=busybox (currently used by the two
# FASTBOOT BoardConfigs and the optional recovery tiny-rootfs build).
# The old custom rootfs path was removed; no in-tree BoardConfig uses it.

##########################################################################################
#	build busybox
##########################################################################################
busybox_menuconfig:
	@$(MAKE) O=$(SYSDRV_BUSYBOX_OBJS_OUTPUT_DIR) ARCH=$(ARCH) CROSS_COMPILE=$(CROSS_COMPILE) menuconfig \
		-C $(BUSYBOX_DIR)/$(BUSYBOX_VER)/
	@cp -f $(SYSDRV_BUSYBOX_OBJS_OUTPUT_DIR)/.config \
			$(SYSDRV_DIR)/tools/board/busybox/$(BUSYBOX_CFG);

BUSYBOX_ROOTFS_DEST := $(if $(strip $(OUTPUT_SYSDRV_RAMDISK_TINY_ROOTFS_DIR)),$(OUTPUT_SYSDRV_RAMDISK_TINY_ROOTFS_DIR),$(SYSDRV_DIR_OUT_ROOTFS))

busybox: prepare
	@echo -e "$(C_GREEN) ==sysdrv== build busybox   $(C_NORMAL)"
		test -f $(SYSDRV_BUSYBOX_OBJS_OUTPUT_DIR)/_install/bin/busybox  || (\
		rm $(SYSDRV_BUSYBOX_OBJS_OUTPUT_DIR) -rf ;\
		mkdir -p $(SYSDRV_BUSYBOX_OBJS_OUTPUT_DIR) ;\
		tar xjf $(SYSDRV_DIR)/tools/board/busybox/$(BUSYBOX_VER).tar.bz2 -C $(BUSYBOX_DIR) ;\
		cp $(SYSDRV_DIR)/tools/board/busybox/$(BUSYBOX_CFG) $(SYSDRV_BUSYBOX_OBJS_OUTPUT_DIR)/.config ;\
		cp -fv $(SYSDRV_DIR)/../project/patches/packages/busybox/1.27.2/*.patch $(SYSDRV_DIR)/../project/patches/packages/busybox/1.27.2/busybox.patch.sh $(BUSYBOX_DIR)/$(BUSYBOX_VER)/;\
		pushd $(BUSYBOX_DIR)/$(BUSYBOX_VER)/;$(SHELL) ./busybox.patch.sh ; $(MAKE) ARCH=$(ARCH) CROSS_COMPILE=$(CROSS_COMPILE) -j$(SYSDRV_JOBS) O=$(SYSDRV_BUSYBOX_OBJS_OUTPUT_DIR)/ || exit 1; popd ;\
		CFLAGS="$(SYSDRV_CROSS_CFLAGS)" \
		$(MAKE) CROSS_COMPILE=$(CROSS_COMPILE) -C $(BUSYBOX_DIR)/$(BUSYBOX_VER) install O=$(SYSDRV_BUSYBOX_OBJS_OUTPUT_DIR) || exit 1;\
	);
	@mkdir -p $(BUSYBOX_ROOTFS_DEST)
ifneq ($(strip $(OUTPUT_SYSDRV_RAMDISK_TINY_ROOTFS_DIR)),)
	tar xf $(SYSDRV_DIR)/tools/board/rootfs_script.tar -C $(BUSYBOX_ROOTFS_DEST)
endif
	$(call MAROC_COPY_PKG_TO_SYSDRV_OUTPUT, $(BUSYBOX_ROOTFS_DEST), \
		$(SYSDRV_DIR)/tools/board/busybox/init \
		$(SYSDRV_BUSYBOX_OBJS_OUTPUT_DIR)/_install)
	@mkdir -p $(BUSYBOX_ROOTFS_DEST)/etc/init.d $(BUSYBOX_ROOTFS_DEST)/userdata
	# luckfox
	cp $(SYSDRV_DIR)/tools/board/android-tools/S99usb0config $(BUSYBOX_ROOTFS_DEST)/etc/init.d
	touch $(BUSYBOX_ROOTFS_DEST)/userdata/.busybox

busybox_clean:
	$(AT)rm -rf $(BUSYBOX_DIR)/$(BUSYBOX_VER)
	$(AT)rm -rf $(BUSYBOX_DIR)/objs_*
