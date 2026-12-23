# shellcheck shell=bash
# Sourced by project/build.sh


function __BUILD_ENABLE_COREDUMP_SCRIPT() {
	local tmp_path coredump2sdcard
	rm -f $RK_PROJECT_PACKAGE_ROOTFS_DIR/etc/profile.d/enable_coredump.sh

	tmp_path=$RK_PROJECT_PACKAGE_ROOTFS_DIR/etc/profile.d/enable_coredump.sh
	coredump2sdcard="$RK_PROJECT_PACKAGE_ROOTFS_DIR/usr/bin/coredump2sdcard.sh"
	cp -f "$PROJECT_TEMPLATE_DIR/coredump2sdcard.sh" "$coredump2sdcard"
	chmod a+x "$coredump2sdcard"

	cp -f "$PROJECT_TEMPLATE_DIR/enable_coredump.sh" "$tmp_path"
	chmod u+x "$tmp_path"
}


function __RELEASE_FILESYSTEM_FILES() {
	if [ "$RK_BUILD_VERSION_TYPE" = "DEBUG" ]; then
		msg_info "RK_BUILD_VERSION_TYPE is DEBUG, ignore strip symbols"
		return
	fi
	local _target_dir
	_target_dir=$1
	msg_info "start to strip $_target_dir"
	if [ -d "$_target_dir" -a -n "${RK_TOOLCHAIN_CROSS}" ]; then
		find "$_target_dir" \( -name "lib*.la" -o -name "lib*.a" \) | xargs rm -rf {}
		rm -rf $(find "$_target_dir" -name pkgconfig)
		find "$_target_dir" -type f \( -perm /111 -o -name '*.so*' \) \
			-not \( -name 'libpthread*.so*' -o -name 'ld-*.so*' -o -name '*.ko' \) -print0 |
			xargs -0 ${RK_TOOLCHAIN_CROSS}-strip 2>/dev/null || true
		find "$_target_dir" -type f -name '*.ko' -print0 |
			xargs -0 ${RK_TOOLCHAIN_CROSS}-strip --strip-debug 2>/dev/null || true
	else
		msg_warn "not found target dir: $_target_dir, ignore"
	fi
}


function __COPY_FILES() {
	mkdir -p "$2"
	if [ -d "$1" ]; then
		cp -rfa $1/* $2
	else
		msg_warn "Please check path [$1] [$2] again"
	fi
}


function __PACKAGE_RESOURCES() {
	local _iqfiles_dir _install_dir _target_dir _avs_calib_install_dir _avs_calib_src
	_target_dir="$1"
	if [ ! -d $_target_dir ]; then
		msg_error "Not found target dir: $_target_dir"
		exit 1
	fi

	_install_dir=$_target_dir/usr
	_iqfiles_dir=$_install_dir/share/iqfiles

	__COPY_FILES $RK_PROJECT_PATH_SYSDRV/kernel_drv_ko/ $_install_dir/ko

	if [ -n "${RK_SOLUTION_MODULE_LOADER:-}" ]; then
		local _loader_src
		case "$RK_SOLUTION_MODULE_LOADER" in
		/*) _loader_src=$RK_SOLUTION_MODULE_LOADER ;;
		*) _loader_src=$PROJECT_TOP_DIR/$RK_SOLUTION_MODULE_LOADER ;;
		esac
		if [ -f "$_loader_src" ]; then
			cp -f "$_loader_src" "$_install_dir/ko/insmod_ko.sh"
			chmod 755 "$_install_dir/ko/insmod_ko.sh"
			msg_info "Installed solution module loader: $RK_SOLUTION_MODULE_LOADER"
		else
			msg_error "Solution module loader not found: $_loader_src"
			exit 1
		fi
	fi

	__COPY_FILES $RK_PROJECT_PATH_MEDIA/bin $_install_dir/bin/
	__COPY_FILES $RK_PROJECT_PATH_MEDIA/lib $_install_dir/lib/
	__COPY_FILES $RK_PROJECT_PATH_MEDIA/share $_install_dir/share/
	__COPY_FILES $RK_PROJECT_PATH_MEDIA/usr $_install_dir/

	_avs_calib_install_dir=$_install_dir/share/avs_calib
	mkdir -p $_avs_calib_install_dir
	if [ -n "$RK_AVS_CALIB" ]; then
		IFS=" "
		for item in $(echo $RK_AVS_CALIB); do
			_avs_calib_src=$RK_PROJECT_PATH_MEDIA/avs_calib/$item
			if [ -f "$_avs_calib_src" ]; then
				if [[ $_avs_calib_src =~ .*pto$ ]]; then
					cp -rfa $_avs_calib_src $_avs_calib_install_dir/calib_file.pto
				else
					cp -rfa $_avs_calib_src $_avs_calib_install_dir/calib_file.xml
				fi
			fi
		done
		IFS=
	fi

	if [ -n "$RK_AVS_LUT" ]; then
		_avs_lut_src=$(find $RK_PROJECT_PATH_MEDIA -name $RK_AVS_LUT)
		if [ -n "$_avs_lut_src" ]; then
			_avs_lut_install_dir=$_install_dir/share/middle_lut
			mkdir -p $_avs_lut_install_dir
			cp -rfa $_avs_lut_src $_avs_lut_install_dir/
		fi
	fi

	mkdir -p $_iqfiles_dir
	if [ -n "$RK_CAMERA_SENSOR_IQFILES" ]; then
		IFS=" "
		for item in $(echo $RK_CAMERA_SENSOR_IQFILES); do
			if [ -f "$RK_PROJECT_PATH_MEDIA/isp_iqfiles/$item" ]; then
				cp -rfa $RK_PROJECT_PATH_MEDIA/isp_iqfiles/$item $_iqfiles_dir
			fi
		done
		IFS=
	fi

	if [ -n "$RK_CAMERA_SENSOR_CAC_BIN" ]; then
		IFS=" "
		for item in $(echo $RK_CAMERA_SENSOR_CAC_BIN); do
			if [ -d "$RK_PROJECT_PATH_MEDIA/isp_iqfiles/$item" ]; then
				cp -rfa $RK_PROJECT_PATH_MEDIA/isp_iqfiles/$item $_iqfiles_dir
			fi
		done
		IFS=
	fi
}


function __MAKE_MOUNT_SCRIPT() {
	echo "$1" >>$RK_PROJECT_FILE_ROOTFS_SCRIPT
}


function __PACKAGE_OEM() {
	# Rebuild the OEM staging tree from scratch so apps deselected by the
	# current board/app experiment do not leak from a previous firmware build.
	rm -rf "$RK_PROJECT_PACKAGE_OEM_DIR"
	mkdir -p "$RK_PROJECT_PACKAGE_OEM_DIR"
	__PACKAGE_RESOURCES $RK_PROJECT_PACKAGE_OEM_DIR
	if [ -d "$RK_PROJECT_PACKAGE_OEM_DIR/usr/share/iqfiles" ]; then
		(
			cd $RK_PROJECT_PACKAGE_ROOTFS_DIR/etc
			ln -sf ../oem/usr/share/iqfiles ./
		)
	fi

	# No default application daemon: applications are built/deployed and
	# started individually, not auto-run from /etc/init.d at every boot.
	# Remove the pre-existing generated hook from older firmware staging.
	rm -f "$RK_PROJECT_PACKAGE_ROOTFS_DIR/etc/init.d/S21appinit"
}


function __PACKAGE_USERDATA() {
	local userdata_media="$RK_PROJECT_PATH_MEDIA/install_to_userdata"

	if [ -d "$userdata_media" ] && [ -n "$(ls -A "$userdata_media")" ]; then
		cp -rfa "$userdata_media"/* "$RK_PROJECT_PACKAGE_USERDATA_DIR"
	fi
}


function __PACKAGE_ROOTFS() {
	if [ ! -d "$RK_PROJECT_PACKAGE_ROOTFS_DIR" ]; then
		msg_error "Build rootfs is not yet complete, packaging cannot proceed!"
		exit 1
	fi

	if [ "$LF_TARGET_ROOTFS" == "buildroot" ] || [ "$LF_TARGET_ROOTFS" == "busybox" ]; then
		build_get_sdk_version
		cat >$RK_PROJECT_PACKAGE_ROOTFS_DIR/bin/sdkinfo <<EOF
#!/bin/sh
echo Build Time:  $(date "+%Y-%m-%d-%T")
echo SDK Version: ${GLOBAL_SDK_VERSION}
EOF
		chmod a+x $RK_PROJECT_PACKAGE_ROOTFS_DIR/bin/sdkinfo
	fi
	__COPY_FILES $RK_PROJECT_PATH_MEDIA/root $RK_PROJECT_PACKAGE_ROOTFS_DIR
	__COPY_FILES $SDK_ROOT_DIR/external $RK_PROJECT_PACKAGE_ROOTFS_DIR

	if [ -d "$RK_PROJECT_PACKAGE_ROOTFS_DIR/usr/share/iqfiles" ]; then
		(
			cd $RK_PROJECT_PACKAGE_ROOTFS_DIR/etc
			ln -sf ../usr/share/iqfiles ./
		)
	fi

	if [ -f $RK_PROJECT_FILE_ROOTFS_SCRIPT ]; then
		chmod a+x $RK_PROJECT_FILE_ROOTFS_SCRIPT
		cp -f $RK_PROJECT_FILE_ROOTFS_SCRIPT $RK_PROJECT_PACKAGE_ROOTFS_DIR/etc/init.d
	fi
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


function __board_hook_path() {
	local hook=$1
	[ -n "$hook" ] || return 1
	case "$hook" in
	/*)
		printf '%s\n' "$hook"
		;;
	*/*)
		printf '%s/%s\n' "$PROJECT_TOP_DIR" "$hook"
		;;
	*)
		printf '%s/rootfs/scripts/%s\n' "$PROJECT_TOP_DIR" "$hook"
		;;
	esac
}


# Prefer a solution's conventional hook when no explicit BoardConfig hook is
# set: solutions/<name>/hooks/<phase>-<boot_medium>.sh, then hooks/<phase>.sh.
function __solution_hook_path() {
	local phase=$1 name path candidate
	for name in ${RK_SOLUTION_NAMES:-}; do
		for candidate in "hooks/$phase-${RK_BOOT_MEDIUM}.sh" "hooks/$phase.sh"; do
			path="$PROJECT_TOP_DIR/solutions/$name/$candidate"
			if [ -f "$path" ]; then
				printf '%s\n' "$path"
				return 0
			fi
		done
	done
	return 1
}


# Execute one hook with an explicit minimal environment. Extra KEY=VALUE
# arguments are appended and override the default context when repeated.
function __run_hook_path() {
	local phase=$1 path=$2
	shift 2
	env -i \
		PATH="$PATH" \
		LC_ALL="${LC_ALL:-C}" \
		HOOK_PHASE="$phase" \
		HOOK_BOARD_ID="${RK_BOARD_ID:-}" \
		HOOK_BOOT_MEDIUM="${RK_BOOT_MEDIUM:-}" \
		HOOK_PROJECT_DIR="${PROJECT_TOP_DIR:-}" \
		HOOK_OUTPUT_DIR="${RK_PROJECT_OUTPUT:-}" \
		HOOK_OUTPUT_IMAGE="${RK_PROJECT_OUTPUT_IMAGE:-}" \
		HOOK_STAGE_ROOTFS="${RK_PROJECT_PACKAGE_ROOTFS_DIR:-}" \
		HOOK_STAGE_OEM="${RK_PROJECT_PACKAGE_OEM_DIR:-}" \
		HOOK_STAGE_USERDATA="${RK_PROJECT_PACKAGE_USERDATA_DIR:-}" \
		HOOK_STAGE_BOOT="${RK_PROJECT_PATH_BOARD_BIN:-}" \
		HOOK_CHIP="${RK_CHIP:-}" \
		HOOK_ARCH="${RK_ARCH:-}" \
		HOOK_KERNEL_DTS="${RK_KERNEL_DTS:-}" \
		HOOK_PC_TOOLS_DIR="${RK_PROJECT_PATH_PC_TOOLS:-}" \
		HOOK_MEDIA_DIR="${RK_PROJECT_PATH_MEDIA:-}" \
		HOOK_SYSDRV_WORK_DIR="${RK_PROJECT_PATH_SYSDRV:-}" \
		HOOK_FASTBOOT_DIR="${RK_PROJECT_PATH_FASTBOOT:-}" \
		HOOK_RAMDISK_DIR="${RK_PROJECT_PATH_RAMDISK:-}" \
		HOOK_RAMDISK_TINY_ROOTFS="${RK_PROJECT_PATH_RAMDISK_TINY_ROOTFS:-}" \
		HOOK_BUILD_APP_TO_OEM_PARTITION="${RK_BUILD_APP_TO_OEM_PARTITION:-n}" \
		RK_BOARD_ID="${RK_BOARD_ID:-}" \
		RK_BOOT_MEDIUM="${RK_BOOT_MEDIUM:-}" \
		RK_PROJECT_OUTPUT_IMAGE="${RK_PROJECT_OUTPUT_IMAGE:-}" \
		RK_PROJECT_PACKAGE_ROOTFS_DIR="${RK_PROJECT_PACKAGE_ROOTFS_DIR:-}" \
		RK_PROJECT_PACKAGE_OEM_DIR="${RK_PROJECT_PACKAGE_OEM_DIR:-}" \
		RK_PROJECT_PACKAGE_USERDATA_DIR="${RK_PROJECT_PACKAGE_USERDATA_DIR:-}" \
		RK_PROJECT_PATH_MEDIA="${RK_PROJECT_PATH_MEDIA:-}" \
		RK_PROJECT_PATH_SYSDRV="${RK_PROJECT_PATH_SYSDRV:-}" \
		"$@" bash "$path"
}


# Run a build/package hook (explicit BoardConfig hook, else discovered solution
# hook). Missing hooks are a no-op.
function run_hook_script() {
	local phase=$1 hook=$2 path
	shift 2
	if [ -n "$hook" ]; then
		path=$(__board_hook_path "$hook") || return 0
	else
		path=$(__solution_hook_path "$phase") || return 0
	fi
	[ -f "$path" ] || return 0
	__run_hook_path "$phase" "$path" "$@"
}


# Run a discovered solution hook. Returns 127 when no solution provides it so
# callers can implement a generic fallback.
function run_solution_hook() {
	local phase=$1 path
	shift
	path=$(__solution_hook_path "$phase") || return 127
	__run_hook_path "$phase" "$path" "$@"
}

