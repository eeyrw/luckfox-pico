# Legacy BusyBox/fastboot/recovery board tools only.
# Buildroot targets use standard Buildroot packages, project BR2_EXTERNAL
# packages (project/buildroot/package/) and project rootfs overlays instead.

ifeq ($(TARGET_ROOTFS),busybox)

tools_board-builds: \
		board-build-toolkits \
		board-build-gdb \
		board-build-eudev \
		board-build-rndis \
		board-build-adbd \
		board-build-e2fsprogs \
		board-build-dosfstools \
		board-build-mtd_utils
	@echo "build tools board done"

tools_board-clean:
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/toolkits distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/gdb distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/eudev distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/rndis distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/android-tools distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/e2fsprogs distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/dosfstools distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/mtd-utils distclean

board-build-toolkits:
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/toolkits

board-build-gdb:
ifeq ($(ENABLE_GDB),y)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/gdb
endif

board-build-eudev:
ifeq ($(ENABLE_EUDEV),y)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/eudev
endif

board-build-rndis:
ifeq ($(ENABLE_RNDIS),y)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/rndis
endif

board-build-adbd:
ifeq ($(ENABLE_ADBD),y)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/android-tools
endif

board-build-e2fsprogs:
ifeq ($(BOOT_MEDIUM),emmc)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/e2fsprogs
endif

board-build-dosfstools:
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/dosfstools

board-build-mtd_utils:
ifneq ($(findstring $(BOOT_MEDIUM),spi_nand slc_nand spi_nor),)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/mtd-utils
ifeq ($(BOOT_MEDIUM),spi_nor)
	@pushd $(SYSDRV_DIR_OUT_ROOTFS)/usr/bin; \
		rm -f nanddump nandwrite \
			ubiattach ubiblock ubidetach ubiformat \
			ubimkvol ubirename ubirmvol ubirsvol; \
	popd;
endif
endif

else

tools_board-builds:
	@echo "boardtools skipped for TARGET_ROOTFS=$(TARGET_ROOTFS)"

tools_board-clean:
	@echo "boardtools clean skipped for TARGET_ROOTFS=$(TARGET_ROOTFS)"

endif
