
tools_board-builds: \
		board-build-toolkits \
		board-build-gdb \
		board-build-eudev \
		board-build-rndis \
		board-build-adbd \
		board-build-rk_ota \
		board-build-rockchip_test \
		board-build-e2fsprogs \
		board-build-sysstat \
		board-build-fio \
		board-build-i2c_tools \
		board-build-dosfstools \
		board-build-exfatprogs \
		board-build-mtd_utils
	@echo "build tools board done"

tools_board-clean:
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/e2fsprogs distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/mtd-utils distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/android-tools distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/eudev distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/toolkits distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/gdb distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/memtester distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/stressapptest distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/rk_ota distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/sysstat distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/fio distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/rockchip_test distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/rndis distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/i2c-tools distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/dosfstools distclean
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/exfatprogs distclean

board-build-toolkits:
ifeq ($(TARGET_ROOTFS),busybox)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/toolkits
endif

board-build-gdb:
ifeq ($(ENABLE_GDB),y)
ifeq ($(TARGET_ROOTFS),busybox)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/gdb;
endif
endif

board-build-eudev:
ifeq ($(ENABLE_EUDEV),y)
ifeq ($(TARGET_ROOTFS),busybox)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/eudev;
endif
endif

board-build-rndis:
ifeq ($(ENABLE_RNDIS),y)
ifeq ($(TARGET_ROOTFS),busybox)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/rndis;
endif
endif

board-build-adbd:
ifeq ($(ENABLE_ADBD),y)
ifeq ($(TARGET_ROOTFS),busybox)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/android-tools
endif
endif

board-build-rk_ota:
ifeq ($(ENABLE_OTA),y)
ifeq ($(TARGET_ROOTFS),busybox)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/rk_ota
endif
endif

board-build-rockchip_test:
ifeq ($(ENABLE_ROCKCHIP_TEST),y)
ifeq ($(TARGET_ROOTFS),busybox)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/rockchip_test
endif
endif

board-build-e2fsprogs:
ifeq ($(BOOT_MEDIUM),emmc)
ifeq ($(TARGET_ROOTFS),busybox)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/e2fsprogs
endif
endif

board-build-mtd_utils:
ifneq ($(findstring $(BOOT_MEDIUM),spi_nand slc_nand spi_nor),)
ifeq ($(TARGET_ROOTFS),busybox)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/mtd-utils
endif
ifeq ($(BOOT_MEDIUM),spi_nor)
ifeq ($(CHIP),rv1106)
ifeq ($(TARGET_ROOTFS),busybox)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/idb_bootconfig
endif
endif
	@pushd $(SYSDRV_DIR_OUT_ROOTFS)/usr/bin; \
		rm -f nanddump nandwrite \
			ubiattach ubiblock ubidetach ubiformat \
			ubimkvol ubirename ubirmvol ubirsvol; \
	popd;
endif
endif
board-build-sysstat:
ifeq ($(ENABLE_SYSSTAT),y)
ifeq ($(TARGET_ROOTFS),busybox)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/sysstat
endif
endif

board-build-fio:
ifeq ($(ENABLE_FIO),y)
ifeq ($(TARGET_ROOTFS),busybox)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/fio
endif
endif

board-build-i2c_tools:
ifeq ($(ENABLE_I2C_TOOLS),y)
ifeq ($(TARGET_ROOTFS),busybox)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/i2c-tools
endif
endif

board-build-dosfstools:
ifeq ($(TARGET_ROOTFS),busybox)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/dosfstools;
endif

board-build-exfatprogs:
ifeq ($(ENABLE_EXFATPROGS),y)
ifeq ($(TARGET_ROOTFS),busybox)
	$(MAKE) -C $(SYSDRV_DIR)/tools/board/exfatprogs;
endif
endif
