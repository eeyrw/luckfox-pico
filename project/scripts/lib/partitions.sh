# shellcheck shell=bash
# Partition parsing, bootargs generation and board config preparation.
# Sourced by project/build.sh.

function __MAKE_MOUNT_SCRIPT() {
	echo "$1" >>$RK_PROJECT_FILE_ROOTFS_SCRIPT
}


function parse_partition_env() {
	if [[ -z "$RK_PARTITION_CMD_IN_ENV" ]]; then
		msg_error "No found partition, please check RK_PARTITION_CMD_IN_ENV in BoardConfig: $BOARD_CONFIG"
		exit 1
	fi

	if ! partition_normalize "$RK_PARTITION_CMD_IN_ENV"; then
		msg_error "Please check RK_PARTITION_CMD_IN_ENV in BoardConfig: $BOARD_CONFIG"
		exit 1
	fi

	GLOBAL_PARTITIONS="$PARTITION_NORMALIZED"
	echo "GLOBAL_PARTITIONS: $GLOBAL_PARTITIONS"
}

function partition_name_exists() {
	local name=$1 part part_name
	for part in $GLOBAL_PARTITIONS; do
		part_name=${part##*(}
		part_name=${part_name%)}
		if [ "$part_name" = "$name" ] || [ "${part_name%_[ab]}" = "$name" ]; then
			return 0
		fi
	done
	return 1
}

function parse_partition_file() {
	local part_size part_offset part_name part_num storage_dev_prefix
	local ramdisk_boot=n
	local IFS=,
	export SYS_BOOTARGS
	export RK_PARTITION_ARGS

	if [ "$RK_ENABLE_RAMDISK_PARTITION" = "y" ]; then
		ramdisk_boot=y
	fi

	parse_partition_env

	mkdir -p $RK_PROJECT_OUTPUT_IMAGE
	case $RK_BOOT_MEDIUM in
	emmc)
		storage_dev_prefix=mmcblk0p
		RK_PARTITION_ARGS="blkdevparts=mmcblk0:$RK_PARTITION_CMD_IN_ENV"
		part_num=1
		;;
	sd_card)
		storage_dev_prefix=mmcblk1p
		RK_PARTITION_ARGS="blkdevparts=mmcblk1:$RK_PARTITION_CMD_IN_ENV"
		part_num=1
		;;
	spi_nor)
		storage_dev_prefix=mtdblock
		RK_PARTITION_ARGS="mtdparts=sfc_nor:$RK_PARTITION_CMD_IN_ENV"
		part_num=0
		;;
	spi_nand)
		storage_dev_prefix=mtd
		RK_PARTITION_ARGS="mtdparts=spi-nand0:$RK_PARTITION_CMD_IN_ENV"
		part_num=0
		fit_target_optional_param="preload_none"
		;;
	slc_nand)
		storage_dev_prefix=mtd
		RK_PARTITION_ARGS="mtdparts=rk-nand:$RK_PARTITION_CMD_IN_ENV"
		part_num=0
		fit_target_optional_param="preload_none"
		;;
	*)
		msg_error "Not support storage medium type: $RK_BOOT_MEDIUM"
		finish_build
		exit 1
		;;
	esac
	echo "${RK_PARTITION_ARGS}" >$ENV_CFG_FILE

	mkdir -p "$(dirname "$RK_PROJECT_FILE_ROOTFS_SCRIPT")"
	cat >"$RK_PROJECT_FILE_ROOTFS_SCRIPT" <<EOF
#!/bin/sh
bootmedium=$RK_BOOT_MEDIUM
linkdev(){
if [ ! -d "/dev/block/by-name" ];then
mkdir -p /dev/block/by-name
cd /dev/block/by-name
EOF

	SYS_BOOTARGS="sys_bootargs="
	for part in $GLOBAL_PARTITIONS; do
		part_size=$(echo $part | cut -d '@' -f1)
		part_offset=$(echo $part | cut -d '(' -f1 | cut -d '@' -f2)
		part_name=$(echo $part | cut -d '(' -f2 | cut -d ')' -f1)

		if [[ $part_size =~ "-" ]]; then
			part_name=${part_name%%:*}
		fi

		if [[ $part_name == "env" ]]; then
			export ENV_SIZE="$part_size"
			export ENV_OFFSET="$part_offset"
		fi

		if [[ $part_name == "meta" ]]; then
			if [ -n "$RK_META_SIZE" ]; then
				msg_info "RK_META_SIZE is $RK_META_SIZE"
			else
				export RK_META_SIZE="$part_size"
			fi
		fi

		if [[ ${part_name%_[a]} == "rootfs" || ${part_name%_[a]} == "system" ]]; then
			case $RK_BOOT_MEDIUM in
			emmc)
				if [ "$ramdisk_boot" = "y" ]; then
					SYS_BOOTARGS="${SYS_BOOTARGS} root=/dev/rd0"
				else
					SYS_BOOTARGS="${SYS_BOOTARGS} root=/dev/mmcblk0p${part_num}"
				fi
				;;
			sd_card)
				if [ "$ramdisk_boot" = "y" ]; then
					SYS_BOOTARGS="${SYS_BOOTARGS} root=/dev/rd0"
				else
					SYS_BOOTARGS="${SYS_BOOTARGS} root=/dev/mmcblk1p${part_num}"
				fi
				;;
			spi_nor)
				if [ "$ramdisk_boot" = "y" ]; then
					SYS_BOOTARGS="${SYS_BOOTARGS} root=/dev/rd0"
				else
					SYS_BOOTARGS="${SYS_BOOTARGS} root=/dev/mtdblock${part_num}"
				fi
				;;
			spi_nand | slc_nand)
				SYS_BOOTARGS="${SYS_BOOTARGS} ubi.mtd=${part_num}"
				;;
			*)
				msg_error "Not support storage medium type: $RK_BOOT_MEDIUM"
				finish_build
				exit 1
				;;
			esac
		fi

		echo "ln -sf /dev/${storage_dev_prefix}${part_num} ${part_name}" >>$RK_PROJECT_FILE_ROOTFS_SCRIPT
		part_num=$((part_num + 1))
	done
	case $RK_BOOT_MEDIUM in
	sd_card)
		cat "$PROJECT_TEMPLATE_DIR/S20linkmount_sd_unmount.sh" >>"$RK_PROJECT_FILE_ROOTFS_SCRIPT"
		;;
	*) ;;
	esac
	echo "fi }" >>"$RK_PROJECT_FILE_ROOTFS_SCRIPT"

	cat "$PROJECT_TEMPLATE_DIR/S20linkmount_mount_part.sh" >>"$RK_PROJECT_FILE_ROOTFS_SCRIPT"
}


function get_partition_size() {
	local target_part_name partitions
	target_part_name=$1
	partitions=${GLOBAL_PARTITIONS}
	if [ -z "$target_part_name" -o -z "$partitions" ]; then
		msg_error "Invalid paramter, exit !!!"
		exit 1
	fi

	IFS=,
	local part_size part_name part_size_bytes
	for part in $partitions; do
		part_size=$(echo $part | cut -d '@' -f1)
		part_name=$(echo $part | cut -d '(' -f2 | cut -d ')' -f1)

		[[ $part_size =~ "-" ]] && continue

		part_size_bytes=$(($part_size))

		if [ "${part_name%_[ab]}" == "${target_part_name%_[ab]}" ]; then
			echo "$part_size_bytes"
			IFS=
			return
		fi
	done
	IFS=

	echo "0"
	return
}


function is_growup_partition() {
	local target_part_name partitions
	target_part_name=$1
	partitions=${GLOBAL_PARTITIONS}
	if [ -z "$target_part_name" -o -z "$partitions" ]; then
		return 1
	fi

	IFS=,
	local part_size part_name
	for part in $partitions; do
		part_size=$(echo $part | cut -d '@' -f1)
		part_name=$(echo $part | cut -d '(' -f2 | cut -d ')' -f1)
		if [ "$part_size" = "-" -a "${part_name%_[ab]}" == "${target_part_name%_[ab]}" ]; then
			IFS=
			return 0
		fi
	done
	IFS=
	return 1
}


function __GET_TARGET_PARTITION_FS_TYPE() {
	check_config RK_PARTITION_FS_TYPE_CFG || return 0
	local ramdisk_boot=n
	[ "$RK_ENABLE_RAMDISK_PARTITION" = "y" ] && ramdisk_boot=y
	msg_info "Partition Filesystem Type Configure: $RK_PARTITION_FS_TYPE_CFG"
	__MAKE_MOUNT_SCRIPT "case "\$1" in start) linkdev;"

	if [ "$RK_ENABLE_RECOVERY" = "y" ]; then
		mkdir -p $(dirname $RK_PROJECT_FILE_RECOVERY_SCRIPT)
		cp -fa $RK_PROJECT_FILE_ROOTFS_SCRIPT $RK_PROJECT_FILE_RECOVERY_SCRIPT
	fi

	local part_fs_type part_name part_mountpoint
	local IFS=,
	for part in $RK_PARTITION_FS_TYPE_CFG; do
		part_name=${part%%@*}
		part_fs_type=${part##*@}
		part_mountpoint=${part%@*}
		part_mountpoint=${part_mountpoint##*@}

		if echo $GLOBAL_PARTITIONS | grep -w $part_name &>/dev/null; then
			export "${part_name%_[ab]}${GLOBAL_FS_TYPE_SUFFIX}=${part_fs_type}"
		else
			msg_error "Not found $part_name from RK_PARTITION_CMD_IN_ENV in BoardConfig: $BOARD_CONFIG"
			exit 1
		fi

		case $part_fs_type in
		ext[234] | jffs2 | squashfs | ubifs | cramfs | romfs | erofs) ;;
		initramfs)
			export OUTPUT_SYSDRV_RAMDISK_DIR=$RK_PROJECT_PATH_RAMDISK
			[[ $part_name =~ "boot" ]] && GLOBAL_INITRAMFS_BOOT_NAME=$part_name
			;;
		*)
			msg_error "Invalid Parameter,Check $(realpath $BOARD_CONFIG):RK_PARTITION_FS_TYPE_CFG !!!"
			exit 1
			;;
		esac

		if [[ $part_name =~ "rootfs" || $part_name =~ "system" ]]; then
			GLOBAL_ROOT_FILESYSTEM_NAME=${part_name%_[ab]}
			export RK_PROJECT_ROOTFS_TYPE=$part_fs_type
			case $RK_BOOT_MEDIUM in
			emmc | sd_card)
				SYS_BOOTARGS="$SYS_BOOTARGS rootfstype=$part_fs_type"
				;;
			spi_nor)
				SYS_BOOTARGS="$SYS_BOOTARGS rootfstype=$part_fs_type"
				;;
			spi_nand | slc_nand)
				case $part_fs_type in
				erofs)
					if [ "$ramdisk_boot" = "y" ]; then
						SYS_BOOTARGS="$SYS_BOOTARGS ubi.block=0,$GLOBAL_ROOT_FILESYSTEM_NAME root=/dev/rd0 rootfstype=$part_fs_type"
					else
						SYS_BOOTARGS="$SYS_BOOTARGS ubi.block=0,$GLOBAL_ROOT_FILESYSTEM_NAME root=/dev/ubiblock0_0 rootfstype=$part_fs_type"
					fi
					;;
				squashfs)
					SYS_BOOTARGS="$SYS_BOOTARGS ubi.block=0,$GLOBAL_ROOT_FILESYSTEM_NAME root=/dev/ubiblock0_0 rootfstype=$part_fs_type"
					;;
				ubifs)
					SYS_BOOTARGS="$SYS_BOOTARGS root=ubi0:$GLOBAL_ROOT_FILESYSTEM_NAME rootfstype=$part_fs_type"
					;;
				*)
					msg_error "Not support rootfs type: $part_fs_type"
					finish_build
					exit 1
					;;
				esac
				;;
			*)
				msg_error "Not support storage medium type: $RK_BOOT_MEDIUM"
				finish_build
				exit 1
				;;
			esac
		fi

		if [[ $part_name =~ "oem" ]]; then
			GLOBAL_OEM_NAME=${part_name%_[ab]}
			export RK_PROJECT_OEM_FS_TYPE=$part_fs_type
			[[ $RK_BUILD_APP_TO_OEM_PARTITION != "y" ]] && continue
		fi

		if [ "$part_name" = "userdata" -a "$RK_ENABLE_RECOVERY" = "y" ]; then
			echo "mount_part $part_name $part_mountpoint $part_fs_type ;" >>$RK_PROJECT_FILE_RECOVERY_SCRIPT
		fi

		__MAKE_MOUNT_SCRIPT "mount_part $part_name $part_mountpoint $part_fs_type ;"
	done

	if [ "$RK_ENABLE_RECOVERY" = "y" ]; then
		echo ";; stop) printf stop \$0 finished\n ;; *) echo Usage: \$0 {start|stop} exit 1 ;; esac" >>$RK_PROJECT_FILE_RECOVERY_SCRIPT
		chmod a+x $RK_PROJECT_FILE_RECOVERY_SCRIPT
	fi

	__MAKE_MOUNT_SCRIPT ";; linkdev) linkdev ;"
	__MAKE_MOUNT_SCRIPT ";; stop) printf stop \$0 finished\n ;; *) echo Usage: \$0 {start|stop} exit 1 ;; esac"
}


__GET_BOOTARGS_FROM_BOARD_CFG() {
	if [ -n "$RK_BOOTARGS_CMA_SIZE" ]; then
		SYS_BOOTARGS="$SYS_BOOTARGS rk_dma_heap_cma=$RK_BOOTARGS_CMA_SIZE"
	fi
}


function __PREPARE_BOARD_CFG() {
	local extra_bootargs rc

	parse_partition_file
	__GET_TARGET_PARTITION_FS_TYPE

	# Solutions may append bootargs (e.g. partition table arguments) via a
	# hooks/bootargs-extra.sh script that prints the extra arguments.
	if extra_bootargs=$(run_solution_hook bootargs-extra \
		HOOK_PARTITION_ARGS="${RK_PARTITION_ARGS:-}" \
		HOOK_PARTITION_CMD="${RK_PARTITION_CMD_IN_ENV:-}"); then
		[ -n "$extra_bootargs" ] && SYS_BOOTARGS="$SYS_BOOTARGS $extra_bootargs"
	else
		rc=$?
		if [ "$rc" -ne 127 ]; then
			msg_error "bootargs-extra solution hook failed ($rc)"
			return "$rc"
		fi
	fi

	__GET_BOOTARGS_FROM_BOARD_CFG
	export RK_KERNEL_CMDLINE_FRAGMENT=${SYS_BOOTARGS#sys_bootargs=}
}
