# shellcheck shell=bash
# Partition image generation and solution-owned boot image hooks.
# Sourced by project/build.sh.

function build_mkimg() {
	local src dst fs_type fs_var_name part_size part_name src_bytes reserve_bytes meta_bytes overhead_bytes min_bytes
	part_name=$1

	if [ -z "${2:-}" ] || [ ! -d "$2" ]; then
		msg_error "Not exist source dir: ${2:-}"
		exit 1
	fi

	ensure_pc_tools

	src=$2
	dst="$RK_PROJECT_OUTPUT_IMAGE/${part_name}.img"

	fs_var_name="${part_name}${GLOBAL_FS_TYPE_SUFFIX}"
	fs_type="${!fs_var_name}"

	part_size=$(get_partition_size "$part_name")
	part_size=${part_size:-0}
	if ((part_size < 1)); then
		if is_growup_partition "$part_name"; then
			if [ "$fs_type" = "ext4" ]; then
				src_real=$(realpath -e "$src" 2>/dev/null || readlink -f "$src" 2>/dev/null || echo "$src")
				src_bytes=$(du -sb "$src_real" 2>/dev/null | awk '{print $1}')
				[ -n "$src_bytes" ] || src_bytes=0
				reserve_bytes=$((src_bytes / 20))
				meta_bytes=$((64 * 1024 * 1024))
				overhead_bytes=$((128 * 1024 * 1024))
				min_bytes=$((128 * 1024 * 1024))
				part_size=$((src_bytes + reserve_bytes + meta_bytes + overhead_bytes))
				if ((part_size < min_bytes)); then
					part_size=$min_bytes
				fi
				msg_warn "Partition [$part_name] is growup (-), use $((part_size / 1024 / 1024))MB to generate ${part_name}.img"
			else
				msg_warn "Partition [$part_name] is growup (-), skip mkimg for fs_type=$fs_type"
				return
			fi
		else
			msg_warn "Not found partition named [$part_name]"
			msg_warn "Please check RK_PARTITION_CMD_IN_ENV in BoardConfig: $BOARD_CONFIG"
			return
		fi
	fi

	if [ "$LF_TARGET_ROOTFS" == "buildroot" ] || [ "$LF_TARGET_ROOTFS" == "busybox" ]; then
		__RELEASE_FILESYSTEM_FILES "$src"
	fi

	msg_info "src=$src"
	msg_info "dst=$dst"
	msg_info "fs_type=$fs_type"
	msg_info "part_name=$part_name"
	msg_info "part_size=$((part_size / 1024 / 1024))MB"

	case "$fs_type" in
	ext4)
		mkfs_ext4.sh "$src" "$dst" "$part_size"
		;;
	jffs2)
		mkfs_jffs2.sh "$src" "$dst" "$part_size"
		;;
	erofs)
		if [ "$part_name" = "boot" ] || [ "${RK_ENABLE_RAMDISK_PARTITION:-}" = "y" ]; then
			if ! run_solution_hook mkimg-boot \
				HOOK_FS_TYPE="$fs_type" \
				HOOK_SOURCE_DIR="$src" \
				HOOK_DST_IMAGE="$dst" \
				HOOK_FIT_OPTIONAL_PARAM="${fit_target_optional_param:-}" \
				HOOK_RAMDISK_PARTITION="${RK_ENABLE_RAMDISK_PARTITION:-n}"; then
				msg_error "No working solution hook for erofs boot image [$part_name]"
				exit 1
			fi
		else
			if storage_is_block; then
				mkfs_erofs.sh "$src" "$dst" "$RK_EROFS_COMP"
			else
				mkfs_ubi.sh "$src" "$(dirname "$dst")" "$part_size" "$part_name" "$fs_type" "$RK_EROFS_COMP"
			fi
		fi
		;;
	squashfs)
		if storage_is_block; then
			mkfs_squashfs.sh "$src" "$dst" "$RK_SQUASHFS_COMP"
		else
			mkfs_ubi.sh "$src" "$(dirname "$dst")" "$part_size" "$part_name" "$fs_type" "$RK_SQUASHFS_COMP"
		fi
		;;
	ubifs)
		mkfs_ubi.sh "$src" "$(dirname "$dst")" "$part_size" "$part_name" "$fs_type" "$RK_UBIFS_COMP"
		;;
	romfs)
		if [ "$part_name" = "boot" ]; then
			if ! run_solution_hook mkimg-boot \
				HOOK_FS_TYPE="$fs_type" \
				HOOK_SOURCE_DIR="$src" \
				HOOK_DST_IMAGE="$dst" \
				HOOK_FIT_OPTIONAL_PARAM="${fit_target_optional_param:-}"; then
				msg_error "No working solution hook for romfs boot image [$part_name]"
				exit 1
			fi
		else
			mkfs_romfs.sh "$src" "$dst"
		fi
		;;
	initramfs)
		if [[ "$part_name" =~ boot ]]; then
			local kernel_image
			local kernel_dtb_file="$RK_PROJECT_PATH_RAMDISK/${RK_KERNEL_DTS/%.dts/.dtb}"

			cp -fa "$PROJECT_TOP_DIR/scripts/boot4recovery.its" "$RK_PROJECT_PATH_RAMDISK/boot4ramdisk.its"

			case "$RK_ARCH" in
			arm)
				kernel_image="$RK_PROJECT_PATH_RAMDISK/zImage"
				;;
			arm64)
				kernel_image="$RK_PROJECT_PATH_RAMDISK/Image.lz4"
				;;
			*)
				msg_error "No such kernel image. ($RK_ARCH)"
				exit 1
				;;
			esac

			mkfs_initramfs.sh "$src" "$RK_PROJECT_PATH_RAMDISK/initramfs.cpio"
			gzip -n -f -9 <"$RK_PROJECT_PATH_RAMDISK/initramfs.cpio" >"$RK_PROJECT_PATH_RAMDISK/initramfs.cpio.gz"

			"$RK_PROJECT_PATH_PC_TOOLS/mk-fitimage.sh" \
				"$RK_PROJECT_PATH_RAMDISK/boot4ramdisk.its" \
				"$RK_PROJECT_PATH_RAMDISK/initramfs.cpio.gz" \
				"$kernel_image" \
				"$kernel_dtb_file" \
				"$RK_PROJECT_PATH_RAMDISK/resource.img" \
				"$dst" \
				"$RK_ARCH" \
				"${fit_target_optional_param:-}"
		else
			mkfs_initramfs.sh "$src" "$dst"
		fi
		;;
	*)
		msg_error "Not support fs type: $fs_type"
		;;
	esac

	finish_build
}
