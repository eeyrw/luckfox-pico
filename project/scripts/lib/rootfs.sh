# shellcheck shell=bash
# Sourced by project/build.sh


function __BUILD_ENABLE_COREDUMP_SCRIPT() {
	local tmp_path coredump2sdcard
	rm -f $RK_PROJECT_PACKAGE_ROOTFS_DIR/etc/profile.d/enable_coredump.sh

	tmp_path=$RK_PROJECT_PACKAGE_ROOTFS_DIR/etc/profile.d/enable_coredump.sh
	coredump2sdcard="$RK_PROJECT_PACKAGE_ROOTFS_DIR/usr/bin/coredump2sdcard.sh"
	cat >$coredump2sdcard <<EOF
#!/bin/sh
exec cat -  > "/mnt/sdcard/core-\$1-\$2"
EOF
	chmod a+x $coredump2sdcard

	cat >$tmp_path <<EOF
#!/bin/sh
if [ "\$(id -u)" -ne 0 ]; then
    return 0 2>/dev/null || exit 0
fi
if [ "\$(id -u)" = "0" ]; then
ulimit -c unlimited
echo "/data/core-%p-%e" > /proc/sys/kernel/core_pattern
echo "| /usr/bin/coredump2sdcard.sh %p %e" > /proc/sys/kernel/core_pattern
fi
EOF
	chmod u+x $tmp_path
}


function __RELEASE_FILESYSTEM_FILES() {
	if [ "$RK_BUILD_VERSION_TYPE" = "DEBUG" ]; then
		msg_info "RK_BUILD_VERSION_TYPE is DEBUG, ignore strip symbols"
		return
	fi
	local _target_dir
	_target_dir=$1
	msg_info "start to strip $_target_dir"
	if [ -d "$_target_dir" -a -n "${RK_PROJECT_TOOLCHAIN_CROSS}" ]; then
		find "$_target_dir" \( -name "lib*.la" -o -name "lib*.a" \) | xargs rm -rf {}
		rm -rf $(find "$_target_dir" -name pkgconfig)
		find "$_target_dir" -type f \( -perm /111 -o -name '*.so*' \) \
			-not \( -name 'libpthread*.so*' -o -name 'ld-*.so*' -o -name '*.ko' \) -print0 |
			xargs -0 ${RK_PROJECT_TOOLCHAIN_CROSS}-strip 2>/dev/null || true
		find "$_target_dir" -type f -name '*.ko' -print0 |
			xargs -0 ${RK_PROJECT_TOOLCHAIN_CROSS}-strip --strip-debug 2>/dev/null || true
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

	__COPY_FILES $RK_PROJECT_PATH_APP/bin $_install_dir/bin/
	__COPY_FILES $RK_PROJECT_PATH_APP/lib $_install_dir/lib/
	__COPY_FILES $RK_PROJECT_PATH_APP/share $_install_dir/share/
	__COPY_FILES $RK_PROJECT_PATH_APP/usr $_install_dir/
	__COPY_FILES $RK_PROJECT_PATH_APP/etc $_install_dir/etc/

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
	mkdir -p $RK_PROJECT_PACKAGE_OEM_DIR
	__PACKAGE_RESOURCES $RK_PROJECT_PACKAGE_OEM_DIR
	if [ -d "$RK_PROJECT_PACKAGE_OEM_DIR/usr/share/iqfiles" ]; then
		(
			cd $RK_PROJECT_PACKAGE_ROOTFS_DIR/etc
			ln -sf ../oem/usr/share/iqfiles ./
		)
	fi

	mkdir -p "$(dirname "$RK_PROJECT_FILE_OEM_SCRIPT")"
	cat >"$RK_PROJECT_FILE_OEM_SCRIPT" <<'EOF'
#!/bin/sh
[ -f /etc/profile.d/RkEnv.sh ] && source /etc/profile.d/RkEnv.sh
case $1 in
	start)
		sh /oem/usr/bin/RkLunch.sh
		;;
	stop)
		sh /oem/usr/bin/RkLunch-stop.sh
		;;
	*)
		exit 1
		;;
esac
EOF

	chmod a+x $RK_PROJECT_FILE_OEM_SCRIPT
	cp -f $RK_PROJECT_FILE_OEM_SCRIPT $RK_PROJECT_PACKAGE_ROOTFS_DIR/etc/init.d
}


function __PACKAGE_USERDATA() {
	local userdata_media="$RK_PROJECT_PATH_MEDIA/install_to_userdata"
	local userdata_app="$RK_PROJECT_PATH_APP/install_to_userdata"

	if [ -d "$userdata_media" ] && [ -n "$(ls -A "$userdata_media")" ]; then
		cp -rfa "$userdata_media"/* "$RK_PROJECT_PACKAGE_USERDATA_DIR"
	fi
	if [ -d "$userdata_app" ] && [ -n "$(ls -A "$userdata_app")" ]; then
		cp -rfa "$userdata_app"/* "$RK_PROJECT_PACKAGE_USERDATA_DIR"
	fi
}


function __PACKAGE_ROOTFS() {
	local rootfs_tarball rootfs_out_dir
	rootfs_tarball="$RK_PROJECT_PATH_SYSDRV/rootfs_${RK_LIBC_TPYE}_${RK_CHIP}.tar"

	if [ ! -f "$rootfs_tarball" ]; then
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
		__COPY_FILES $RK_PROJECT_PATH_APP/root $RK_PROJECT_PACKAGE_ROOTFS_DIR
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

function parse_partition_file() {
	local part_size part_offset part_name part_num storage_dev_prefix
	local IFS=,
	export SYS_BOOTARGS
	export RK_PARTITION_ARGS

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
				if [ "$RK_ENABLE_FASTBOOT" = "y" -a "$RK_ENABLE_RAMDISK_PARTITION" = "y" ]; then
					SYS_BOOTARGS="${SYS_BOOTARGS} root=/dev/rd0"
				else
					SYS_BOOTARGS="${SYS_BOOTARGS} root=/dev/mmcblk0p${part_num}"
				fi
				;;
			sd_card)
				if [ "$RK_ENABLE_FASTBOOT" = "y" -a "$RK_ENABLE_RAMDISK_PARTITION" = "y" ]; then
					SYS_BOOTARGS="${SYS_BOOTARGS} root=/dev/rd0"
				else
					SYS_BOOTARGS="${SYS_BOOTARGS} root=/dev/mmcblk1p${part_num}"
				fi
				;;
			spi_nor)
				if [ "$RK_ENABLE_FASTBOOT" = "y" -a "$RK_ENABLE_RAMDISK_PARTITION" = "y" ]; then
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
		cat >>"$RK_PROJECT_FILE_ROOTFS_SCRIPT" <<'EOF'
for i in $(seq 5 8); do
	det_partition="/dev/mmcblk1p$i"
	mount_point=$(mount | grep "$det_partition" | awk '{print $3}')
	if [ -n "$mount_point" ]; then
	echo "Unmounting : $det_partition ($mount_point)"
	umount "$det_partition"
	else
	echo "Partition is not mounted: $det_partition"
	fi
done
EOF
		;;
	*) ;;
	esac
	echo "fi }" >>"$RK_PROJECT_FILE_ROOTFS_SCRIPT"

	cat >>"$RK_PROJECT_FILE_ROOTFS_SCRIPT" <<'EOF'
mount_part(){
if [ -z "$1" -o -z "$2" -o -z "$3" ];then
	echo "Invalid paramter, exit !!!"
	exit 1
fi
root_dev=$(mountpoint -n /)
root_dev=${root_dev%% *}
partname=$1
part_dev=/dev/block/by-name/$1
mountpt=$2
part_fstype=$3
part_realdev=$(realpath $part_dev)

if [ ! -d $mountpt ]; then
	if [ "$mountpt" = "IGNORE" -a "emmc" = "$bootmedium" ];then
		if [ "$root_dev" = "$part_realdev" ];then
			resize2fs $part_dev
		fi
		return 0;
	elif [ "$mountpt" = "IGNORE" -a "sd_card" = "$bootmedium" ];then
		if [ "$root_dev" = "$part_realdev" ];then
			resize2fs $part_dev
		fi
		return 0;
	else
		echo "${0} info: mount point path [$mountpt] not found, skip..."
		return 1;
	fi
fi

if test -h $part_dev; then
case $bootmedium in
	emmc|sd_card)
		if [ "$root_dev" = "$part_realdev" ];then
			resize2fs $part_dev
		else
			e2fsck -y $part_dev
			mount -t $part_fstype $part_dev $mountpt
			if [ $? -eq 0 ]; then
				resize2fs $part_dev
				tune2fs $part_dev -L $partname
			else
				echo "mount $partname error, try to format..."
				mke2fs -F -L $partname $part_dev  && \
					tune2fs -c 0 -i 0 $part_dev && \
					mount -t $part_fstype $part_dev $mountpt
			fi
		fi
		;;
	spi_nand|slc_nand)
		if [ $partname = "rootfs" ];then
			echo "rootfs mount on $root_dev"
		elif [ "$part_fstype" = "ubifs" ]; then
			part_no=$(echo $part_realdev | grep -oE "[0-9]*$")
			ubi_dev=/dev/ubi${part_no}
			ubi_vol=${ubi_dev}_0
			mount | grep $ubi_vol
			if [ $? -eq 0 ];then
				echo "***********$partname has been mounted***********"
			else
				if [ ! -e $ubi_vol ];then
					echo "***********$ubi_vol not exist***********"
					if [ ! -e $ubi_dev ];then
						echo "***********$ubi_dev not exist***********"
						ubiattach /dev/ubi_ctrl -m $part_no -d $part_no
						if [ $? -ne 0 ];then
							echo "ubiattach $part_realdev error, try to format..."
							ubiformat -y $part_realdev
							ubiattach /dev/ubi_ctrl -m $part_no -d $part_no
						fi
					fi
					ubi_info_dir=/sys/class/ubi/ubi${part_no}
					avail_eraseblocks=$(cat $ubi_info_dir/avail_eraseblocks)
					eraseblock_size=$(cat $ubi_info_dir/eraseblock_size)
					echo "try to make volume: $ubi_vol ..."
					ubimkvol $ubi_dev -N $partname -s $((avail_eraseblocks*eraseblock_size))
				fi
				mount -t $part_fstype $ubi_vol $mountpt
			fi
		elif [ "$part_fstype" = "squashfs" ]; then
			part_no=$(echo $part_realdev | grep -oE "[0-9]*$")
			ubi_dev=/dev/ubi${part_no}
			ubi_vol=${ubi_dev}_0
			ubi_block=/dev/ubiblock${part_no}_0
			mount | grep $ubi_block
			if [ $? -eq 0 ];then
				echo "***********$partname has been mounted***********"
			else
				if [ ! -e $ubi_block ];then
					echo "***********$ubi_block not exist***********"
					ubiattach /dev/ubi_ctrl -m $part_no -d $part_no
					if [ $? -ne 0 ];then
						echo "ubiattach $part_realdev error, return !!!"
						echo "Please check the device: $part_realdev"
						return 1
					fi
					ubiblock -c $ubi_vol
				fi
				mount -t $part_fstype $ubi_block $mountpt
			fi
		elif [ "$part_fstype" = "erofs" ]; then
			part_no=$(echo $part_realdev | grep -oE "[0-9]*$")
			ubi_dev=/dev/ubi${part_no}
			ubi_vol=${ubi_dev}_0
			ubi_block=/dev/ubiblock${part_no}_0
			mount | grep $ubi_block
			if [ $? -eq 0 ];then
				echo "***********$partname has been mounted***********"
			else
				if [ ! -e $ubi_block ];then
					echo "***********$ubi_block not exist***********"
					ubiattach /dev/ubi_ctrl -m $part_no -d $part_no
					if [ $? -ne 0 ];then
						echo "ubiattach $part_realdev error, return !!!"
						echo "Please check the device: $part_realdev"
						return 1
					fi
					ubiblock -c $ubi_vol
				fi
				mount -t $part_fstype $ubi_block $mountpt
			fi
		else
			echo "Error: wrong filesystem type: $part_fstype, return !!!"
			return 1
		fi
		;;
	spi_nor)
		if [ "$root_dev" = "$part_realdev" ];then
			echo "***********$part_dev has been mounted, skipping***********"
		else
			echo "mount -t $part_fstype $part_dev $mountpt"
			mount -t $part_fstype $part_dev $mountpt
			if [ $? -eq 0 ]; then
				echo "***********succeed in mounting***********"
			elif [ "$part_fstype" = "jffs2" ]; then
				echo "mount $partname error, try to format..."
				echo "flash_erase -j ${part_realdev/block/} 0 0 && mount -t $part_fstype $part_dev $mountpt"
				flash_erase -j ${part_realdev/block/} 0 0 && mount -t $part_fstype $part_dev $mountpt
			else
				echo "mount $partname error, skipping! Please check the filesystem."
			fi
		fi
		;;
	*)
		echo "Invalid Parameter: Check bootmedium !!!"
		exit 1
		;;
esac
fi
}
EOF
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
			eval "export ${part_name%_[ab]}$GLOBAL_FS_TYPE_SUFFIX=$part_fs_type"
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
					if [ "$RK_ENABLE_FASTBOOT" = "y" -a "$RK_ENABLE_RAMDISK_PARTITION" = "y" ]; then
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
	parse_partition_file
	__GET_TARGET_PARTITION_FS_TYPE
	if [ "$RK_ENABLE_FASTBOOT" = "y" ]; then
		SYS_BOOTARGS="$SYS_BOOTARGS $RK_PARTITION_ARGS"
	fi
	__GET_BOOTARGS_FROM_BOARD_CFG

	export RK_KERNEL_CMDLINE_FRAGMENT=${SYS_BOOTARGS#sys_bootargs=}
}


function __RUN_POST_CLEAN_FILES() {
	echo "================================================================================"

	local dir_find todo_files
	if [ -d "$RK_PROJECT_PACKAGE_ROOTFS_DIR" ]; then
		dir_find="$RK_PROJECT_PACKAGE_ROOTFS_DIR"
	fi
	if [ -d "$RK_PROJECT_PACKAGE_OEM_DIR" ]; then
		dir_find="$dir_find $RK_PROJECT_PACKAGE_OEM_DIR"
	fi

	if [ -n "$RK_AUDIO_MODEL" ]; then
		if find $dir_find -type f -name "rkaudio*.rknn" | grep -w $RK_AUDIO_MODEL; then
			echo "Found config RK_AUDIO_MODEL: $RK_AUDIO_MODEL"
			todo_files=$(find $dir_find -name "rkaudio*.rknn" | grep -v $RK_AUDIO_MODEL || echo "")
			if [ -n "$todo_files" ]; then
				rm -rfv $todo_files
			fi
		fi
		if [ "$RK_AUDIO_MODEL" = "NONE" ]; then
			todo_files=$(find $dir_find -name "rkaudio*.rknn")
			if [ -n "$todo_files" ]; then
				rm -rfv $todo_files
			fi
		fi
	fi
	echo "================================================================================"

	if [ -n "$RK_AIISP_MODEL" ]; then
		if find $dir_find -type f -name $RK_AIISP_MODEL | grep -w $RK_AIISP_MODEL; then
			echo "Found config RK_AIISP_MODEL: $RK_AIISP_MODEL"
			todo_files=$(find $dir_find -name "*.aiisp" | grep -v $RK_AIISP_MODEL || echo "")
			if [ -n "$todo_files" ]; then
				rm -rfv $todo_files
			fi
		fi
		if [ "$RK_AIISP_MODEL" = "NONE" ]; then
			todo_files=$(find $dir_find -name "librkpostisp.so" -o -name "*.aiisp" || echo "")
			if [ -n "$todo_files" ]; then
				rm -rfv $todo_files
			fi
		fi
	fi
	echo "================================================================================"

	if [ -n "$RK_NPU_MODEL" ]; then
		if find $dir_find -type f -name $RK_NPU_MODEL | grep -w $RK_NPU_MODEL; then
			todo_files=$(find $dir_find -type f -name "object*.data" | grep -v $RK_NPU_MODEL)
			if [ -n "$todo_files" ]; then
				rm -rfv $todo_files
			fi

			local target_npu_data
			target_npu_data=$(find $dir_find -type f -name $RK_NPU_MODEL)
			if [ ! "${RK_NPU_MODEL}x" = "object_detection_pfp.datax" ]; then
				if [ "$RK_BUILD_APP_TO_OEM_PARTITION" = "y" ]; then
					mkdir -p $RK_PROJECT_PACKAGE_OEM_DIR/usr/lib
					mv $target_npu_data $RK_PROJECT_PACKAGE_OEM_DIR/usr/lib/object_detection_pfp.data
				else
					mkdir -p $RK_PROJECT_PACKAGE_ROOTFS_DIR/oem/usr/lib
					mv $target_npu_data $RK_PROJECT_PACKAGE_ROOTFS_DIR/oem/usr/lib/object_detection_pfp.data
				fi
			fi
		fi
		if [ "$RK_NPU_MODEL" = "NONE" ]; then
			todo_files=$(find $dir_find -name "object*.data" || echo "")
			if [ -n "$todo_files" ]; then
				rm -rfv $todo_files
			fi
		fi
	fi
	echo "================================================================================"

}


function __RUN_POST_BUILD_SCRIPT() {
	local tmp_path
	tmp_path=$(realpath $BOARD_CONFIG)
	tmp_path=$(dirname $tmp_path)
	if [ -f "$tmp_path/$RK_POST_BUILD_SCRIPT" ]; then
		$tmp_path/$RK_POST_BUILD_SCRIPT
	fi
	__RUN_POST_CLEAN_FILES
}


function __RUN_PRE_BUILD_OEM_SCRIPT() {
	local tmp_path
	tmp_path=$(realpath $BOARD_CONFIG)
	tmp_path=$(dirname $tmp_path)

	__RUN_POST_CLEAN_FILES

	if [ -f "$tmp_path/$RK_PRE_BUILD_OEM_SCRIPT" ]; then
		bash -x $tmp_path/$RK_PRE_BUILD_OEM_SCRIPT
	fi

}


function __RUN_POST_BUILD_USERDATA_SCRIPT() {
	local tmp_path
	tmp_path=$(realpath $BOARD_CONFIG)
	tmp_path=$(dirname $tmp_path)
	if [ -f "$tmp_path/$RK_PRE_BUILD_USERDATA_SCRIPT" ]; then
		bash -x $tmp_path/$RK_PRE_BUILD_USERDATA_SCRIPT
	fi
}

