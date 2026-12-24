##########################################################################################
#	prepare rootfs
##########################################################################################
rootfs_prepare: prepare
	@echo -e "$(C_GREEN) ==sysdrv== prepare rootfs   $(C_NORMAL)"
	rm -rf $(SYSDRV_DIR_OUT_ROOTFS)
	mkdir -p $(SYSDRV_DIR_OUT_ROOTFS)
ifeq ($(TARGET_ROOTFS),buildroot)
	@echo -e "$(C_GREEN) ==sysdrv== buildroot rootfs: base files provided by Buildroot + external rootfs overlay $(C_NORMAL)"
else
	# Legacy BusyBox rootfs base skeleton; recovery extracts the same base
	# through legacy_rootfs_base when invoking busybox directly.
	$(MAKE) -C $(SYSDRV_DIR) legacy_rootfs_base
	tar xjf $(TOOLCHAIN_DIR)/$(TOOLCHAIN_RUNTIME_LIB)/$(TOOLCHAIN_RUNTIME_LIB_C) -C $(SYSDRV_DIR_OUT_ROOTFS)
	pushd $(SYSDRV_DIR_OUT_ROOTFS)/lib/ ; mv -fv \
		libasan_preinit.o \
		libasan.so* \
		libtsan.so* \
		libubsan.so* \
		libSegFault.so \
		libmemusage.so* \
		libpcprofile.so* \
		libthread_db*.so* \
		libBrokenLocale* \
		libinproctrace.so \
		$(SYSDRV_DIR_OUT_BOARD); \
	popd
endif

##########################################################################################
#   build buildroot
#   author :luckfox team
#	date:2023-11-11
##########################################################################################

buildroot_menuconfig:
	@echo -e "$(C_GREEN) ==sysdrv== buildroot menuconfig   $(C_NORMAL)"
	$(MAKE) BR2_EXTERNAL=$(BUILDROOT_EXTERNAL) $(BUILDROOT_DEFCONFIG) -C $(BUILDROOT_DIR)/$(BUILDROOT_VER)
	$(MAKE) BR2_EXTERNAL=$(BUILDROOT_EXTERNAL) menuconfig -C $(BUILDROOT_DIR)/$(BUILDROOT_VER)

buildroot_savedefconfig:
	@echo -e "$(C_GREEN) ==sysdrv== buildroot savedefconfig   $(C_NORMAL)"
	$(MAKE) BR2_EXTERNAL=$(BUILDROOT_EXTERNAL) savedefconfig -C $(BUILDROOT_DIR)/$(BUILDROOT_VER)

define BUILDROOT_UNPACK
	rm -rf $(BUILDROOT_DIR)/$(BUILDROOT_VER)
	mkdir -p $(BUILDROOT_DIR)
	tar xzf $(SYSDRV_DIR)/tools/board/buildroot/$(BUILDROOT_VER).tar.gz -C $(BUILDROOT_DIR)
endef

buildroot_create:
	@echo -e "$(C_GREEN) ==sysdrv== buildroot create   $(C_NORMAL)"
	$(BUILDROOT_UNPACK)
	touch $(BUILDROOT_DIR)/$(BUILDROOT_VER)/.sdk_prepared

$(BUILDROOT_DIR)/$(BUILDROOT_VER)/.sdk_prepared:
	@echo -e "$(C_GREEN) ==sysdrv== buildroot unpack   $(C_NORMAL)"
	$(BUILDROOT_UNPACK)
	touch $(BUILDROOT_DIR)/$(BUILDROOT_VER)/.sdk_prepared

buildroot: prepare $(BUILDROOT_DIR)/$(BUILDROOT_VER)/.sdk_prepared
	@echo -e "$(C_GREEN) ==sysdrv== build buildroot   $(C_NORMAL)"
	$(MAKE) BR2_EXTERNAL=$(BUILDROOT_EXTERNAL) ARCH=$(ARCH) CROSS_COMPILE=$(CROSS_COMPILE) $(BUILDROOT_DEFCONFIG) -C $(BUILDROOT_DIR)/$(BUILDROOT_VER)
ifneq ($(strip $(BUILDROOT_FRAGMENT_PATHS)),)
	@echo -e "$(C_GREEN) ==sysdrv== merge Buildroot fragments: $(BUILDROOT_ALL_FRAGMENTS)$(C_NORMAL)"
	$(BUILDROOT_FRAGMENT_SCRIPT) $(BUILDROOT_DIR)/$(BUILDROOT_VER)/.config \
		$(BUILDROOT_DIR)/$(BUILDROOT_VER)/.config.solution $(BUILDROOT_FRAGMENT_PATHS)
	mv -f $(BUILDROOT_DIR)/$(BUILDROOT_VER)/.config.solution $(BUILDROOT_DIR)/$(BUILDROOT_VER)/.config
	$(MAKE) BR2_EXTERNAL=$(BUILDROOT_EXTERNAL) ARCH=$(ARCH) CROSS_COMPILE=$(CROSS_COMPILE) olddefconfig -C $(BUILDROOT_DIR)/$(BUILDROOT_VER)
endif
	# Primary/backup sites are defined deterministically in the BR2_EXTERNAL
	# defconfig; do not mutate .config based on build-time network probing.
	$(MAKE) BR2_EXTERNAL=$(BUILDROOT_EXTERNAL) ARCH=$(ARCH) CROSS_COMPILE=$(CROSS_COMPILE) source -C $(BUILDROOT_DIR)/$(BUILDROOT_VER)
	$(MAKE) BR2_EXTERNAL=$(BUILDROOT_EXTERNAL) ARCH=$(ARCH) CROSS_COMPILE=$(CROSS_COMPILE) $(RK_MAKE_JOBS_FLAG) -C $(BUILDROOT_DIR)/$(BUILDROOT_VER)

	tar xf $(BUILDROOT_DIR)/$(BUILDROOT_VER)/output/images/rootfs.tar -C $(SYSDRV_DIR_OUT_ROOTFS)

buildroot_clean:
	$(AT)rm -rf "$(BUILDROOT_DIR)/$(BUILDROOT_VER)"

