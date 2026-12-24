##########################################################################################
#	build uboot
##########################################################################################
uboot_prepare_src:
	@$(SYNC_PATCHED_SOURCE_SCRIPT) uboot "$(UBOOT_VENDOR_DIR)" "$(UBOOT_DIR)" \
		"$(UBOOT_PATCH_DIR)" "$(UBOOT_PATCH_MANIFEST)"
	@set -e; \
		rk_src="$(UBOOT_RKBIN_VENDOR_DIR)"; \
		rk_dst="$(UBOOT_RKBIN_WORK_DIR)"; \
		repo="$(abspath $(SYSDRV_DIR)/..)"; \
		rk_key=$$(git -C "$$repo" rev-parse HEAD:sysdrv/source/uboot/rkbin 2>/dev/null || echo unknown); \
		if [ ! -d "$$rk_dst" ] || [ "$$(cat "$$rk_dst/.project-source.stamp" 2>/dev/null || true)" != "$$rk_key" ]; then \
			rm -rf "$$rk_dst"; \
			mkdir -p "$$(dirname "$$rk_dst")"; \
			cp -a "$$rk_src" "$$rk_dst"; \
			printf '%s\n' "$$rk_key" > "$$rk_dst/.project-source.stamp"; \
		fi

uboot: prepare uboot_prepare_src
	@echo -e "$(C_GREEN) ==sysdrv== build uboot  $(C_NORMAL)"
	@test -f "$(UBOOT_CFG_SRC)" || { echo "U-Boot defconfig not found: $(UBOOT_CFG) ($(UBOOT_CFG_SRC))" >&2; exit 1; }
	@if [ ! -x "$(UBOOT_DIR)/scripts/kconfig/conf" ]; then \
		$(MAKE) -C "$(UBOOT_DIR)" sandbox_defconfig >/dev/null || exit 1; \
	fi
	cd $(UBOOT_DIR) && ./scripts/kconfig/conf --defconfig="$(UBOOT_CFG_SRC)" Kconfig || exit 1
ifneq ($(strip $(UBOOT_CFG_FRAGMENT_PATHS)),)
	cd $(UBOOT_DIR) && ./scripts/kconfig/merge_config.sh -m .config \
		$(UBOOT_CFG_FRAGMENT_PATHS) && \
		./scripts/kconfig/conf --olddefconfig Kconfig || exit 1
endif
	@set -e; cd $(UBOOT_DIR); \
		dt=$$(sed -n 's/^CONFIG_DEFAULT_DEVICE_TREE="\(.*\)"/\1/p' .config); \
		ext_dts=""; \
		for d in $(UBOOT_DTS_DIRS); do \
			if [ -f "$$d/$$dt.dts" ]; then ext_dts="$$d/$$dt.dts"; break; fi; \
		done; \
		ext_env=""; \
		if [ -n "$$ext_dts" ]; then \
			echo "Using external U-Boot DTS: $$ext_dts"; \
			$(MAKE) -C $(UBOOT_DIR) prepare scripts; \
			$(BOARD_DTB_SCRIPT) uboot $(UBOOT_DIR) "$$ext_dts" "$(UBOOT_DIR)/arch/arm/dts/$$dt.dtb"; \
			ext_env="EXT_DTB=$(UBOOT_DIR)/arch/arm/dts/$$dt.dtb"; \
		fi; \
		env $$ext_env $(UBOOT_COMPILE_MAKE) $(UBOOT_COMPILE_MAKE_OPTS) CROSS_COMPILE=$(CROSS_COMPILE)
	$(AT)test ! -f $(UBOOT_DIR)/uboot.img || cp -fv $(UBOOT_DIR)/uboot.img $(SYSDRV_DIR_OUT_IMAGE)
ifeq ($(UBOOT_NAND_PAGE_SIZE),4096)
	$(RKBIN_DIR)/tools/programmer_image_tool -i $(UBOOT_DIR)/$(DOWNLOAD_SRC_BIN) \
		-b $(UBOOT_NAND_BLOCK_SIZE) -p 4 -2 -t spinand -o $(SYSDRV_DIR_OUT_IMAGE) || exit 1
else
	$(AT)cp -fv $(UBOOT_DIR)/$(IDBLOCK_SRC_BIN) $(SYSDRV_DIR_OUT_IMAGE)/$(IDBLOCK_IMG)
endif
	$(AT)cp -fv $(UBOOT_DIR)/$(DOWNLOAD_SRC_BIN) $(SYSDRV_DIR_OUT_IMAGE)/$(DOWNLOAD_BIN)
		$(AT)pushd $(UBOOT_DIR);tar cjf $(SYSDRV_DIR_OUT_BOARD)/uboot.debug.tar.bz2 \
		./spl/u-boot-spl \
		./u-boot \
		./u-boot.map \
		./spl/u-boot-spl.bin \
		./u-boot.bin; popd;
	$(call MAROC_COPY_PKG_TO_SYSDRV_OUTPUT, $(OUTPUT_IMAGE_PATH), \
		$(SYSDRV_DIR_OUT_IMAGE)/$(IDBLOCK_IMG) \
		$(SYSDRV_DIR_OUT_IMAGE)/uboot.img \
		$(SYSDRV_DIR_OUT_IMAGE)/$(DOWNLOAD_BIN))
	$(call MAROC_COPY_PKG_TO_SYSDRV_OUTPUT, $(OUTPUT_BOARD_BIN_PATH), \
		$(SYSDRV_DIR_OUT_BOARD)/uboot.debug.tar.bz2)

uboot_clean:
	@if [ -d "$(UBOOT_DIR)" ]; then \
		rm -rf "$(UBOOT_DIR)/fit" "$(UBOOT_DIR)/dts/dt.dtb" \
			"$(UBOOT_DIR)"/arch/arm/dts/rv1106-luckfox*.dtb; \
		pushd "$(UBOOT_DIR)" >/dev/null; \
		$(MAKE) CROSS_COMPILE=$(CROSS_COMPILE) distclean >/dev/null || true; \
		popd >/dev/null; \
	fi

