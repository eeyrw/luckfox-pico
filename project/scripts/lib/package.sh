# shellcheck shell=bash
# Sourced by project/build.sh


function build_mkimg() {
	local src dst fs_type fs_var_name part_size part_name src_bytes reserve_bytes meta_bytes overhead_bytes min_bytes
	part_name=$1

	if [ -z "$2" -o ! -d "$2" ]; then
		msg_error "Not exist source dir: $2"
		exit 1
	fi

	if [ ! -f $RK_PROJECT_PATH_PC_TOOLS/mk-fitimage.sh \
		-o ! -f $RK_PROJECT_PATH_PC_TOOLS/mkimage \
		-o ! -f $RK_PROJECT_PATH_PC_TOOLS/compress_tool ]; then
		build_tool
	fi

	src=$2
	dst=$RK_PROJECT_OUTPUT_IMAGE/${part_name}.img

	fs_var_name="${part_name}${GLOBAL_FS_TYPE_SUFFIX}"
	fs_type="${!fs_var_name}"

	part_size=$(get_partition_size $part_name)
	if [ $((part_size)) -lt 1 ]; then
		if is_growup_partition $part_name; then
			if [ "$fs_type" = "ext4" ]; then
				src_real=$(realpath -e "$src" 2>/dev/null || readlink -f "$src" 2>/dev/null || echo "$src")
				src_bytes=$(du -sb "$src_real" 2>/dev/null | awk '{print $1}')
				[ -n "$src_bytes" ] || src_bytes=0
				reserve_bytes=$((src_bytes / 20))
				meta_bytes=$((64 * 1024 * 1024))
				overhead_bytes=$((128 * 1024 * 1024))
				min_bytes=$((128 * 1024 * 1024))
				part_size=$((src_bytes + reserve_bytes + meta_bytes + overhead_bytes))
				[ $((part_size)) -ge $((min_bytes)) ] || part_size=$min_bytes
				msg_warn "Partition [$part_name] is growup (-), use $((part_size / 1024 / 1024))MB to generate ${part_name}.img"
			else
				msg_warn "Partition [$part_name] is growup (-), skip mkimg for fs_type=$fs_type"
				return
			fi
		else
			msg_warn "ot found partition named [$part_name]"
			msg_warn "Please check RK_PARTITION_CMD_IN_ENV in BoardConfig: $BOARD_CONFIG"
			return
		fi
	fi

	if [ "$LF_TARGET_ROOTFS" == "buildroot" ] || [ "$LF_TARGET_ROOTFS" == "busybox" ]; then
		__RELEASE_FILESYSTEM_FILES $src
	fi

	msg_info "src=$src"
	msg_info "dst=$dst"
	msg_info "fs_type=$fs_type"
	msg_info "part_name=$part_name"
	msg_info "part_size=$((part_size / 1024 / 1024))MB"

	case $fs_type in
	ext4)
		$RK_PROJECT_TOOLS_MKFS_EXT4 $src $dst $part_size
		;;
	jffs2)
		$RK_PROJECT_TOOLS_MKFS_JFFS2 $src $dst $part_size
		;;
	erofs)
		if [ $part_name == "boot" -o "$RK_ENABLE_RAMDISK_PARTITION" = "y" ]; then
			local kernel_dtb_file="$RK_PROJECT_PATH_FASTBOOT/${RK_KERNEL_DTS/%.dts/.dtb}"

			if [ "$RK_BOOT_MEDIUM" = "spi_nand" ]; then
				cat $RK_PROJECT_PATH_FASTBOOT/Image | $RK_PROJECT_PATH_PC_TOOLS/compress_tool -9 >$RK_PROJECT_PATH_FASTBOOT/Image.gz
			else
				cat $RK_PROJECT_PATH_FASTBOOT/Image | $RK_PROJECT_PATH_PC_TOOLS/compress_tool -f -5 >$RK_PROJECT_PATH_FASTBOOT/Image.gz
			fi
			cp -fa $PROJECT_TOP_DIR/solutions/fastboot/scripts/$RK_CHIP-boot-tb.its $RK_PROJECT_PATH_FASTBOOT/boot-tb.its

			$RK_PROJECT_TOOLS_MKFS_EROFS $src $RK_PROJECT_PATH_FASTBOOT/rootfs_erofs.img
			cat $RK_PROJECT_PATH_FASTBOOT/rootfs_erofs.img | gzip -n -f -9 >$RK_PROJECT_PATH_FASTBOOT/rootfs_erofs.img.gz

			if [ "$RK_ENABLE_RAMDISK_PARTITION" = "y" ]; then
				cp -fa $PROJECT_TOP_DIR/solutions/fastboot/scripts/$RK_CHIP-boot-tb-no-ramdisk.its $RK_PROJECT_PATH_FASTBOOT/boot-tb-no-ramdisk.its
				cp -fa $PROJECT_TOP_DIR/solutions/fastboot/scripts/$RK_CHIP-boot-tb-ramdisk.its $RK_PROJECT_PATH_FASTBOOT/boot-tb-ramdisk.its
				$RK_PROJECT_PATH_PC_TOOLS/mk-fitimage.sh \
					$RK_PROJECT_PATH_FASTBOOT/boot-tb-no-ramdisk.its \
					$(realpath $RK_PROJECT_PATH_FASTBOOT/rootfs_erofs.img.gz) \
					$(realpath $RK_PROJECT_PATH_FASTBOOT/Image.gz) \
					$(realpath $kernel_dtb_file) \
					$(realpath $RK_PROJECT_PATH_FASTBOOT/resource.img) \
					$RK_PROJECT_OUTPUT_IMAGE/boot.img \
					$RK_ARCH \
					$fit_target_optional_param
				$RK_PROJECT_PATH_PC_TOOLS/mk-fitimage.sh \
					$RK_PROJECT_PATH_FASTBOOT/boot-tb-ramdisk.its \
					$(realpath $RK_PROJECT_PATH_FASTBOOT/rootfs_erofs.img.gz) \
					$(realpath $RK_PROJECT_PATH_FASTBOOT/Image.gz) \
					$(realpath $kernel_dtb_file) \
					$(realpath $RK_PROJECT_PATH_FASTBOOT/resource.img) \
					$dst \
					$RK_ARCH \
					$fit_target_optional_param
			else
				$RK_PROJECT_PATH_PC_TOOLS/mk-fitimage.sh \
					$RK_PROJECT_PATH_FASTBOOT/boot-tb.its \
					$(realpath $RK_PROJECT_PATH_FASTBOOT/rootfs_erofs.img.gz) \
					$(realpath $RK_PROJECT_PATH_FASTBOOT/Image.gz) \
					$(realpath $kernel_dtb_file) \
					$(realpath $RK_PROJECT_PATH_FASTBOOT/resource.img) \
					$dst \
					$RK_ARCH \
					$fit_target_optional_param
			fi
		else
			if [ "$RK_BOOT_MEDIUM" = "emmc" -o "$RK_BOOT_MEDIUM" = "spi_nor" -o "$RK_BOOT_MEDIUM" = "sd_card" ]; then
				$RK_PROJECT_TOOLS_MKFS_EROFS $src $dst $RK_EROFS_COMP
			else
				$RK_PROJECT_TOOLS_MKFS_UBIFS $src $(dirname $dst) $part_size $part_name $fs_type $RK_EROFS_COMP
			fi
		fi
		;;
	squashfs)
		if [ "$RK_BOOT_MEDIUM" = "emmc" -o "$RK_BOOT_MEDIUM" = "spi_nor" -o "$RK_BOOT_MEDIUM" = "sd_card" ]; then
			$RK_PROJECT_TOOLS_MKFS_SQUASHFS $src $dst $RK_SQUASHFS_COMP
		else
			$RK_PROJECT_TOOLS_MKFS_UBIFS $src $(dirname $dst) $part_size $part_name $fs_type $RK_SQUASHFS_COMP
		fi
		;;
	ubifs)
		$RK_PROJECT_TOOLS_MKFS_UBIFS $src $(dirname $dst) $part_size $part_name $fs_type $RK_UBIFS_COMP
		;;
	romfs)
		if [ $part_name == "boot" ]; then
			local kernel_dtb_file="$RK_PROJECT_PATH_FASTBOOT/${RK_KERNEL_DTS/%.dts/.dtb}"

			cat $RK_PROJECT_PATH_FASTBOOT/Image | $RK_PROJECT_PATH_PC_TOOLS/compress_tool >$RK_PROJECT_PATH_FASTBOOT/Image.gz
			cp -fa $PROJECT_TOP_DIR/solutions/fastboot/scripts/$RK_CHIP-boot-tb.its $RK_PROJECT_PATH_FASTBOOT/boot-tb.its

			$RK_PROJECT_TOOLS_MKFS_ROMFS $src $RK_PROJECT_PATH_FASTBOOT/rootfs_romfs.img
			cat $RK_PROJECT_PATH_FASTBOOT/rootfs_romfs.img | gzip -n -f -9 >$RK_PROJECT_PATH_FASTBOOT/rootfs_romfs.img.gz

			$RK_PROJECT_PATH_PC_TOOLS/mk-fitimage.sh \
				$RK_PROJECT_PATH_FASTBOOT/boot-tb.its \
				$(realpath $RK_PROJECT_PATH_FASTBOOT/rootfs_romfs.img.gz) \
				$(realpath $RK_PROJECT_PATH_FASTBOOT/Image.gz) \
				$(realpath $kernel_dtb_file) \
				$(realpath $RK_PROJECT_PATH_FASTBOOT/resource.img) \
				$dst \
				$RK_ARCH \
				$fit_target_optional_param
		else
			$RK_PROJECT_TOOLS_MKFS_ROMFS $src $dst
		fi
		;;
	initramfs)
		if [[ $part_name =~ "boot" ]]; then
			local kernel_image
			local kernel_dtb_file="$RK_PROJECT_PATH_RAMDISK/${RK_KERNEL_DTS/%.dts/.dtb}"

			cp -fa $PROJECT_TOP_DIR/scripts/boot4recovery.its $RK_PROJECT_PATH_RAMDISK/boot4ramdisk.its

			case "$RK_ARCH" in
			arm)
				kernel_image="$RK_PROJECT_PATH_RAMDISK/zImage"
				;;
			arm64)
				kernel_image="$RK_PROJECT_PATH_RAMDISK/Image.lz4"
				;;
			*)
				echo "No such kernel image. ($RK_ARCH)"
				;;
			esac

			$RK_PROJECT_TOOLS_MKFS_INITRAMFS $src $RK_PROJECT_PATH_RAMDISK/initramfs.cpio
			cat $RK_PROJECT_PATH_RAMDISK/initramfs.cpio | gzip -n -f -9 >$RK_PROJECT_PATH_RAMDISK/initramfs.cpio.gz

			$RK_PROJECT_PATH_PC_TOOLS/mk-fitimage.sh \
				$RK_PROJECT_PATH_RAMDISK/boot4ramdisk.its \
				$RK_PROJECT_PATH_RAMDISK/initramfs.cpio.gz \
				$kernel_image \
				$kernel_dtb_file \
				$RK_PROJECT_PATH_RAMDISK/resource.img \
				$dst \
				$RK_ARCH \
				$fit_target_optional_param
		else
			$RK_PROJECT_TOOLS_MKFS_INITRAMFS $src $dst
		fi
		;;
	*)
		msg_error "Not support fs type: $fs_type"
		;;
	esac

	finish_build
}


function build_firmware() {
	check_config RK_PARTITION_CMD_IN_ENV || return 0

	local required_stages=(uboot kernel rootfs media)
	check_stage_stamps "${required_stages[@]}" || exit 1

	build_env

	if [ "$RK_ENABLE_FASTBOOT" = "y" ]; then
		build_meta
	fi

	mkdir -p ${RK_PROJECT_OUTPUT_IMAGE}

	if [ "$RK_ENABLE_RECOVERY" = "y" -a -f $PROJECT_TOP_DIR/scripts/${RK_MISC:=recovery-misc.img} ]; then
		cp -fv $PROJECT_TOP_DIR/scripts/$RK_MISC ${RK_PROJECT_OUTPUT_IMAGE}/misc.img
	fi

	__PACKAGE_ROOTFS
	__PACKAGE_OEM

	__BUILD_ENABLE_COREDUMP_SCRIPT

	run_hook_script pre-oem "${RK_PRE_BUILD_OEM_SCRIPT:-}"

	if [ "$RK_BUILD_APP_TO_OEM_PARTITION" = "y" ]; then
		rm -rf $RK_PROJECT_PACKAGE_ROOTFS_DIR/oem/*
		mkdir -p $RK_PROJECT_PACKAGE_ROOTFS_DIR/oem
		build_mkimg $GLOBAL_OEM_NAME $RK_PROJECT_PACKAGE_OEM_DIR
	else
		rm -rf "$RK_PROJECT_PACKAGE_ROOTFS_DIR/oem"
		mkdir -p "$RK_PROJECT_PACKAGE_ROOTFS_DIR/oem"
		__COPY_FILES $RK_PROJECT_PACKAGE_OEM_DIR $RK_PROJECT_PACKAGE_ROOTFS_DIR/oem
		rm -rf $RK_PROJECT_PACKAGE_OEM_DIR
	fi

	run_hook_script post-build "${RK_POST_BUILD_SCRIPT:-}"
	# Buildroot applies RK_POST_OVERLAY through its post-build hook during
	# rootfs generation. Legacy busybox rootfs still needs it here.
	if [ "$LF_TARGET_ROOTFS" != "buildroot" ] && [ -n "$RK_POST_OVERLAY" ]; then
		"$BUILDROOT_EXTERNAL_DIR/board/luckfox/post-build.sh" "$RK_PROJECT_PACKAGE_ROOTFS_DIR"
	fi

	if [ -n "$GLOBAL_INITRAMFS_BOOT_NAME" ]; then
		build_mkimg boot $RK_PROJECT_PACKAGE_ROOTFS_DIR
	fi

	if [ "$RK_ENABLE_FASTBOOT" = "y" ]; then
		if [ "$RK_ENABLE_RAMDISK_PARTITION" = "y" ]; then
			build_mkimg $GLOBAL_ROOT_FILESYSTEM_NAME $RK_PROJECT_PACKAGE_ROOTFS_DIR
		else
			build_mkimg boot $RK_PROJECT_PACKAGE_ROOTFS_DIR
		fi
	else
		build_mkimg $GLOBAL_ROOT_FILESYSTEM_NAME $RK_PROJECT_PACKAGE_ROOTFS_DIR
	fi

	# package a empty userdata parition image
	mkdir -p $RK_PROJECT_PACKAGE_USERDATA_DIR
	if [ "$RK_ENABLE_FASTBOOT" != "y" ]; then
		__PACKAGE_USERDATA
		run_hook_script pre-userdata "${RK_PRE_BUILD_USERDATA_SCRIPT:-}"
	fi
	build_mkimg userdata $RK_PROJECT_PACKAGE_USERDATA_DIR

	build_tftp_sd_update

	[ "$RK_ENABLE_RECOVERY" = "y" -o "$RK_ENABLE_OTA" = "y" ] && build_ota
	build_updateimg

	# Spi_nand mklink: replace symlinks with real files for update image packing
	if [ "${RK_BOOT_MEDIUM}" = "spi_nand" ]; then
		msg_info "SPI_NAND: replacing image symlinks with real files"
		local -a files
		if [ "${RK_ENABLE_FASTBOOT}" = "y" ]; then
			files=("${RK_PROJECT_OUTPUT_IMAGE}/userdata.img")
		else
			files=("${RK_PROJECT_OUTPUT_IMAGE}/oem.img"
				"${RK_PROJECT_OUTPUT_IMAGE}/rootfs.img"
				"${RK_PROJECT_OUTPUT_IMAGE}/userdata.img")
		fi

		local file filename target
		for file in "${files[@]}"; do
			if [ -e "$file" ]; then
				filename=$(basename "$file")
				target=$(readlink -f "$file")
				rm "$file"
				mv "$target" "$RK_PROJECT_OUTPUT_IMAGE/$filename"
			fi
		done
		find "${RK_PROJECT_OUTPUT_IMAGE}" -type f -name "*.ubi" -exec rm {} +
	fi

	# sdcard package
	if [ "${RK_BOOT_MEDIUM}" = "sd_card" ]; then
		msg_info "SD_CARD: packaging sd_update.img"
		$PACK_TOOL_PATH/lf_blkenvpackage --trim -i "${RK_PROJECT_OUTPUT_IMAGE}" -o "${RK_PROJECT_OUTPUT_IMAGE}/sd_update.img"
	fi

	msg_info "Firmware images generated in: $RK_PROJECT_OUTPUT_IMAGE"
	ls -lh "$RK_PROJECT_OUTPUT_IMAGE" | sed 's/^/    /'
	finish_build
}


function build_ota() {
	check_config RK_ENABLE_RECOVERY || check_config RK_ENABLE_OTA || return 0

	local update_img=() tar_cmd
	tar_cmd=(tar -cvhf "$RK_PROJECT_OUTPUT_IMAGE/update_ota.tar" -C "$RK_PROJECT_OUTPUT_IMAGE")

	if [ -z "$RK_OTA_RESOURCE" ]; then
		for img in uboot.img boot.img rootfs.img; do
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
	# copy tools
	mkdir -p $RK_PROJECT_PATH_PC_TOOLS
	if [ ! -f $RK_PROJECT_PATH_PC_TOOLS/mk-tftp_sd_update.sh ]; then
		build_tool
	fi

	if [ "$RK_BOOT_MEDIUM" = "sd_card" ]; then
		$RK_PROJECT_PATH_PC_TOOLS/mk-tftp_sd_update.sh $GLOBAL_PARTITIONS $RK_PROJECT_OUTPUT_IMAGE emmc
	else
		$RK_PROJECT_PATH_PC_TOOLS/mk-tftp_sd_update.sh $GLOBAL_PARTITIONS $RK_PROJECT_OUTPUT_IMAGE $RK_BOOT_MEDIUM
	fi

	finish_build
}


function build_updateimg() {
	# Enable building if env partition is no exist
	check_config ENV_SIZE || return 0

	IMAGE_PATH=$RK_PROJECT_OUTPUT_IMAGE
	PACK_TOOL_PATH=$SDK_ROOT_DIR/tools/linux/Linux_Pack_Firmware

	# run update.img package script
	$PACK_TOOL_PATH/mk-update_pack.sh -id $RK_CHIP -i $IMAGE_PATH

	finish_build
}


function build_unpack_updateimg() {
	IMAGE_PATH=$RK_PROJECT_OUTPUT_IMAGE/update.img
	UNPACK_FILE_DIR=$RK_PROJECT_OUTPUT_IMAGE/unpack
	PACK_TOOL_PATH=$SDK_ROOT_DIR/tools/linux/Linux_Pack_Firmware

	# run update.img unpack script
	mkdir -p $UNPACK_FILE_DIR
	$PACK_TOOL_PATH/mk-update_unpack.sh -i $IMAGE_PATH -o $UNPACK_FILE_DIR

	finish_build
}


function build_factory() {
	local nand_block_size nand_page_size nand_oob_size

	IMAGE_PATH=$RK_PROJECT_OUTPUT_IMAGE/update.img
	FACTORY_FILE_DIR=$RK_PROJECT_OUTPUT_IMAGE/factory
	PROGRAMMER_TOOL_PATH=$SDK_ROOT_DIR/tools/linux/SocToolKit/bin/linux

	nand_block_size=${RK_NAND_BLOCK_SIZE:-0x20000}
	nand_block_size=$((nand_block_size / 1024))
	nand_page_size=${RK_NAND_PAGE_SIZE:-2048}
	nand_page_size=$((nand_page_size / 1024))
	nand_oob_size=${RK_NAND_OOB_SIZE:-128}

	# run programmer image tool
	mkdir -p $FACTORY_FILE_DIR
	case $RK_BOOT_MEDIUM in
	emmc | sd_card)
		$PROGRAMMER_TOOL_PATH/programmer_image_tool -i $IMAGE_PATH -o $FACTORY_FILE_DIR -t emmc
		;;
	spi_nor)
		$PROGRAMMER_TOOL_PATH/programmer_image_tool -i $IMAGE_PATH -o $FACTORY_FILE_DIR -t spinor
		;;
	spi_nand)
		msg_info "spi_nand default: block_size = ${nand_block_size}KB, page_size = ${nand_page_size}KB"
		$PROGRAMMER_TOOL_PATH/programmer_image_tool -i $IMAGE_PATH -o $FACTORY_FILE_DIR -t spinand -b $nand_block_size -p $nand_page_size
		;;
	slc_nand)
		msg_info "slc_nand default: block_size = ${nand_block_size}KB, page_size = ${nand_page_size}KB, oob_size = ${nand_oob_size}B"
		$PROGRAMMER_TOOL_PATH/programmer_image_tool -i $IMAGE_PATH -o $FACTORY_FILE_DIR -t slc -b $nand_block_size -p $nand_page_size -s $nand_oob_size
		;;
	*)
		echo "Not support storage medium type: $RK_BOOT_MEDIUM"
		exit 1
		;;
	esac

	finish_build
}

