# shellcheck shell=bash
# Sourced by project/build.sh


function build_firmware() {
	check_config RK_PARTITION_CMD_IN_ENV || return 0

	local required_stages=(uboot kernel driver rootfs media)
	if [ "${RK_ENABLE_RECOVERY:-}" = "y" ]; then
		required_stages+=(recovery)
	fi
	check_stage_stamps "${required_stages[@]}" || exit 1

	build_env

	if [ -n "${RK_META_SIZE:-}" ]; then
		build_meta
	fi

	mkdir -p "$RK_PROJECT_OUTPUT_IMAGE"

	local misc_image="${RK_MISC:-recovery-misc.img}"
	if [ "$RK_ENABLE_RECOVERY" = "y" ] && [ -f "$PROJECT_TOP_DIR/scripts/$misc_image" ]; then
		cp -fv "$PROJECT_TOP_DIR/scripts/$misc_image" "${RK_PROJECT_OUTPUT_IMAGE}/misc.img"
	fi

	__PACKAGE_ROOTFS
	__PACKAGE_OEM

	__BUILD_ENABLE_COREDUMP_SCRIPT

	run_hook_script pre-oem "${RK_PRE_BUILD_OEM_SCRIPT:-}"

	if [ "$RK_BUILD_APP_TO_OEM_PARTITION" = "y" ]; then
		rm -rf "$RK_PROJECT_PACKAGE_ROOTFS_DIR/oem"
		mkdir -p "$RK_PROJECT_PACKAGE_ROOTFS_DIR/oem"
		build_mkimg "$GLOBAL_OEM_NAME" "$RK_PROJECT_PACKAGE_OEM_DIR"
	else
		rm -rf "$RK_PROJECT_PACKAGE_ROOTFS_DIR/oem"
		mkdir -p "$RK_PROJECT_PACKAGE_ROOTFS_DIR/oem"
		__COPY_FILES "$RK_PROJECT_PACKAGE_OEM_DIR" "$RK_PROJECT_PACKAGE_ROOTFS_DIR/oem"
		rm -rf "$RK_PROJECT_PACKAGE_OEM_DIR"
	fi

	run_hook_script post-build "${RK_POST_BUILD_SCRIPT:-}"
	# Buildroot applies RK_POST_OVERLAY through its post-build hook during
	# rootfs generation. Legacy busybox rootfs still needs it here.
	if [ "$LF_TARGET_ROOTFS" != "buildroot" ] && [ -n "$RK_POST_OVERLAY" ]; then
		"$BUILDROOT_EXTERNAL_DIR/board/luckfox/post-build.sh" "$RK_PROJECT_PACKAGE_ROOTFS_DIR"
	fi

	if [ -n "$GLOBAL_INITRAMFS_BOOT_NAME" ]; then
		build_mkimg boot "$RK_PROJECT_PACKAGE_ROOTFS_DIR"
	fi

	if [ "${RK_ENABLE_RAMDISK_PARTITION:-}" = "y" ] ||
		partition_name_exists "$GLOBAL_ROOT_FILESYSTEM_NAME"; then
		build_mkimg "$GLOBAL_ROOT_FILESYSTEM_NAME" "$RK_PROJECT_PACKAGE_ROOTFS_DIR"
	else
		build_mkimg boot "$RK_PROJECT_PACKAGE_ROOTFS_DIR"
	fi

	# Rebuild the userdata staging tree from scratch so files removed from
	# media/install_to_userdata do not leak into the next firmware image.
	rm -rf "$RK_PROJECT_PACKAGE_USERDATA_DIR"
	mkdir -p "$RK_PROJECT_PACKAGE_USERDATA_DIR"
	if [ "$LF_TARGET_ROOTFS" = "buildroot" ]; then
		__PACKAGE_USERDATA
		run_hook_script pre-userdata "${RK_PRE_BUILD_USERDATA_SCRIPT:-}"
	fi
	build_mkimg userdata "$RK_PROJECT_PACKAGE_USERDATA_DIR"

	build_tftp_sd_update

	if [ "$RK_ENABLE_RECOVERY" = "y" ] || [ "$RK_ENABLE_OTA" = "y" ]; then
		build_ota
	fi
	build_updateimg

	# SPI NAND UBI images are generated as symlinks to variant-specific .ubi
	# files. Materialize the selected images before packing update.img, then
	# remove the remaining temporary variants.
	if [ "${RK_BOOT_MEDIUM}" = "spi_nand" ]; then
		msg_info "SPI_NAND: replacing image symlinks with real files"
		local -a files=("${RK_PROJECT_OUTPUT_IMAGE}/${GLOBAL_OEM_NAME}.img"
			"${RK_PROJECT_OUTPUT_IMAGE}/${GLOBAL_ROOT_FILESYSTEM_NAME}.img"
			"${RK_PROJECT_OUTPUT_IMAGE}/userdata.img")

		local file tmp_file
		for file in "${files[@]}"; do
			if [ -L "$file" ] && [ -e "$file" ]; then
				tmp_file="${file}.tmp.$$"
				cp -fL "$file" "$tmp_file"
				rm -f "$file"
				mv -f "$tmp_file" "$file"
			fi
		done
		find "${RK_PROJECT_OUTPUT_IMAGE}" -maxdepth 1 -type f -name "*.ubi" -delete
	fi

	# sdcard package
	if [ "${RK_BOOT_MEDIUM}" = "sd_card" ]; then
		local pack_tool_path="$SDK_ROOT_DIR/tools/linux/Linux_Pack_Firmware"
		msg_info "SD_CARD: packaging sd_update.img"
		"$pack_tool_path/lf_blkenvpackage" --trim -i "${RK_PROJECT_OUTPUT_IMAGE}" -o "${RK_PROJECT_OUTPUT_IMAGE}/sd_update.img"
	fi

	msg_info "Firmware images generated in: $RK_PROJECT_OUTPUT_IMAGE"
	ls -lh "$RK_PROJECT_OUTPUT_IMAGE" | sed 's/^/    /'
	finish_build
}


function build_ota() {
	if [ "${RK_ENABLE_RECOVERY:-}" != "y" ] && [ "${RK_ENABLE_OTA:-}" != "y" ]; then
		msg_info "Skipping build_ota: RK_ENABLE_RECOVERY/RK_ENABLE_OTA is not enabled."
		return 0
	fi

	local update_img=() tar_cmd
	tar_cmd=(tar -cvhf "$RK_PROJECT_OUTPUT_IMAGE/update_ota.tar" -C "$RK_PROJECT_OUTPUT_IMAGE")

	if [ -z "${RK_OTA_RESOURCE:-}" ]; then
		for img in uboot.img boot.img "${GLOBAL_ROOT_FILESYSTEM_NAME}.img"; do
			if [ -f "$RK_PROJECT_OUTPUT_IMAGE/$img" ]; then
				update_img+=("$img")
			else
				msg_warn "Not found $img, check again!!!"
			fi
		done
	else
		read -r -a update_img <<<"$RK_OTA_RESOURCE"
	fi

	if [ "$RK_ENABLE_RECOVERY" = "y" ]; then
		tar_cmd+=(-C "$OTA_SCRIPT_PATH" RK_OTA_update.sh)
	fi

	tar_cmd+=("${update_img[@]}")
	"${tar_cmd[@]}"

	finish_build
}


function build_tftp_sd_update() {
	ensure_pc_tools

	if [ "$RK_BOOT_MEDIUM" = "sd_card" ]; then
		"$RK_PROJECT_PATH_PC_TOOLS/mk-tftp_sd_update.sh" "$GLOBAL_PARTITIONS" "$RK_PROJECT_OUTPUT_IMAGE" emmc
	else
		"$RK_PROJECT_PATH_PC_TOOLS/mk-tftp_sd_update.sh" "$GLOBAL_PARTITIONS" "$RK_PROJECT_OUTPUT_IMAGE" "$RK_BOOT_MEDIUM"
	fi

	finish_build
}


function build_updateimg() {
	# Enable building if env partition does not exist
	check_config ENV_SIZE || return 0

	IMAGE_PATH=$RK_PROJECT_OUTPUT_IMAGE
	PACK_TOOL_PATH=$SDK_ROOT_DIR/tools/linux/Linux_Pack_Firmware

	# run update.img package script
	"$PACK_TOOL_PATH/mk-update_pack.sh" -id "$RK_CHIP" -i "$IMAGE_PATH"

	finish_build
}


function build_unpack_updateimg() {
	IMAGE_PATH=$RK_PROJECT_OUTPUT_IMAGE/update.img
	UNPACK_FILE_DIR=$RK_PROJECT_OUTPUT_IMAGE/unpack
	PACK_TOOL_PATH=$SDK_ROOT_DIR/tools/linux/Linux_Pack_Firmware

	if [ ! -f "$IMAGE_PATH" ]; then
		msg_error "update.img not found: $IMAGE_PATH"
		exit 1
	fi

	# run update.img unpack script
	mkdir -p "$UNPACK_FILE_DIR"
	"$PACK_TOOL_PATH/mk-update_unpack.sh" -i "$IMAGE_PATH" -o "$UNPACK_FILE_DIR"

	finish_build
}


function build_factory() {
	local nand_block_size nand_page_size nand_oob_size

	IMAGE_PATH=$RK_PROJECT_OUTPUT_IMAGE/update.img
	FACTORY_FILE_DIR=$RK_PROJECT_OUTPUT_IMAGE/factory
	PROGRAMMER_TOOL_PATH=$SDK_ROOT_DIR/tools/linux/SocToolKit/bin/linux

	if [ ! -f "$IMAGE_PATH" ]; then
		msg_error "update.img not found: $IMAGE_PATH"
		exit 1
	fi

	nand_block_size=${RK_NAND_BLOCK_SIZE:-0x20000}
	nand_block_size=$((nand_block_size / 1024))
	nand_page_size=${RK_NAND_PAGE_SIZE:-2048}
	nand_page_size=$((nand_page_size / 1024))
	nand_oob_size=${RK_NAND_OOB_SIZE:-128}

	# run programmer image tool
	mkdir -p "$FACTORY_FILE_DIR"
	case $RK_BOOT_MEDIUM in
	emmc | sd_card)
		"$PROGRAMMER_TOOL_PATH/programmer_image_tool" -i "$IMAGE_PATH" -o "$FACTORY_FILE_DIR" -t emmc
		;;
	spi_nor)
		"$PROGRAMMER_TOOL_PATH/programmer_image_tool" -i "$IMAGE_PATH" -o "$FACTORY_FILE_DIR" -t spinor
		;;
	spi_nand)
		msg_info "spi_nand default: block_size = ${nand_block_size}KB, page_size = ${nand_page_size}KB"
		"$PROGRAMMER_TOOL_PATH/programmer_image_tool" -i "$IMAGE_PATH" -o "$FACTORY_FILE_DIR" -t spinand -b "$nand_block_size" -p "$nand_page_size"
		;;
	slc_nand)
		msg_info "slc_nand default: block_size = ${nand_block_size}KB, page_size = ${nand_page_size}KB, oob_size = ${nand_oob_size}B"
		"$PROGRAMMER_TOOL_PATH/programmer_image_tool" -i "$IMAGE_PATH" -o "$FACTORY_FILE_DIR" -t slc -b "$nand_block_size" -p "$nand_page_size" -s "$nand_oob_size"
		;;
	*)
		msg_error "Not support storage medium type: $RK_BOOT_MEDIUM"
		exit 1
		;;
	esac

	finish_build
}

