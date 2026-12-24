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
	if [ -d "$_target_dir" ] && [ -n "${RK_TOOLCHAIN_CROSS:-}" ]; then
		find "$_target_dir" \( -name "lib*.la" -o -name "lib*.a" \) -exec rm -rf {} +
		find "$_target_dir" -type d -name pkgconfig -exec rm -rf {} +
		find "$_target_dir" -type f \( -perm /111 -o -name '*.so*' \) \
			-not \( -name 'libpthread*.so*' -o -name 'ld-*.so*' -o -name '*.ko' \) -print0 |
			xargs -0 -r "${RK_TOOLCHAIN_CROSS}-strip" 2>/dev/null || true
		find "$_target_dir" -type f -name '*.ko' -print0 |
			xargs -0 -r "${RK_TOOLCHAIN_CROSS}-strip" --strip-debug 2>/dev/null || true
	else
		msg_warn "not found target dir: $_target_dir, ignore"
	fi
}


function __COPY_FILES() {
	mkdir -p "$2"
	if [ -d "$1" ]; then
		cp -a "$1"/. "$2"/
	else
		msg_warn "Please check path [$1] [$2] again"
	fi
}


function __PACKAGE_RESOURCES() {
	local _iqfiles_dir _install_dir _target_dir _avs_calib_install_dir _avs_calib_src
	local item
	local -a items=()
	_target_dir="$1"
	if [ ! -d "$_target_dir" ]; then
		msg_error "Not found target dir: $_target_dir"
		exit 1
	fi

	_install_dir=$_target_dir/usr
	_iqfiles_dir=$_install_dir/share/iqfiles

	__COPY_FILES "$RK_PROJECT_PATH_SYSDRV/kernel_drv_ko/" "$_install_dir/ko"

	if [ -n "${RK_SOLUTION_MODULE_LOADER:-}" ]; then
		local _loader_src
		case "$RK_SOLUTION_MODULE_LOADER" in
		/*) _loader_src=$RK_SOLUTION_MODULE_LOADER ;;
		*) _loader_src="$PROJECT_TOP_DIR/$RK_SOLUTION_MODULE_LOADER" ;;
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

	__COPY_FILES "$RK_PROJECT_PATH_MEDIA/bin" "$_install_dir/bin/"
	__COPY_FILES "$RK_PROJECT_PATH_MEDIA/lib" "$_install_dir/lib/"
	__COPY_FILES "$RK_PROJECT_PATH_MEDIA/share" "$_install_dir/share/"
	__COPY_FILES "$RK_PROJECT_PATH_MEDIA/usr" "$_install_dir/"

	_avs_calib_install_dir="$_install_dir/share/avs_calib"
	mkdir -p "$_avs_calib_install_dir"
	if [ -n "${RK_AVS_CALIB:-}" ]; then
		items=()
		read -r -a items <<<"$RK_AVS_CALIB"
		for item in "${items[@]}"; do
			_avs_calib_src="$RK_PROJECT_PATH_MEDIA/avs_calib/$item"
			if [ -f "$_avs_calib_src" ]; then
				if [[ $_avs_calib_src =~ .*pto$ ]]; then
					cp -rfa "$_avs_calib_src" "$_avs_calib_install_dir/calib_file.pto"
				else
					cp -rfa "$_avs_calib_src" "$_avs_calib_install_dir/calib_file.xml"
				fi
			fi
		done
	fi

	if [ -n "${RK_AVS_LUT:-}" ]; then
		_avs_lut_src=$(find "$RK_PROJECT_PATH_MEDIA" -name "$RK_AVS_LUT" -print -quit 2>/dev/null || true)
		if [ -n "$_avs_lut_src" ]; then
			_avs_lut_install_dir="$_install_dir/share/middle_lut"
			mkdir -p "$_avs_lut_install_dir"
			cp -rfa "$_avs_lut_src" "$_avs_lut_install_dir/"
		fi
	fi

	mkdir -p "$_iqfiles_dir"
	if [ -n "${RK_CAMERA_SENSOR_IQFILES:-}" ]; then
		items=()
		read -r -a items <<<"$RK_CAMERA_SENSOR_IQFILES"
		for item in "${items[@]}"; do
			if [ -f "$RK_PROJECT_PATH_MEDIA/isp_iqfiles/$item" ]; then
				cp -rfa "$RK_PROJECT_PATH_MEDIA/isp_iqfiles/$item" "$_iqfiles_dir"
			fi
		done
	fi

	if [ -n "${RK_CAMERA_SENSOR_CAC_BIN:-}" ]; then
		items=()
		read -r -a items <<<"$RK_CAMERA_SENSOR_CAC_BIN"
		for item in "${items[@]}"; do
			if [ -d "$RK_PROJECT_PATH_MEDIA/isp_iqfiles/$item" ]; then
				cp -rfa "$RK_PROJECT_PATH_MEDIA/isp_iqfiles/$item" "$_iqfiles_dir"
			fi
		done
	fi
}


function __PACKAGE_OEM() {
	# Rebuild the OEM staging tree from scratch so apps deselected by the
	# current board/app experiment do not leak from a previous firmware build.
	rm -rf "$RK_PROJECT_PACKAGE_OEM_DIR"
	mkdir -p "$RK_PROJECT_PACKAGE_OEM_DIR"
	__PACKAGE_RESOURCES "$RK_PROJECT_PACKAGE_OEM_DIR"
	if [ -d "$RK_PROJECT_PACKAGE_OEM_DIR/usr/share/iqfiles" ]; then
		(
			cd "$RK_PROJECT_PACKAGE_ROOTFS_DIR/etc"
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

	if [ -d "$userdata_media" ]; then
		mkdir -p "$RK_PROJECT_PACKAGE_USERDATA_DIR"
		cp -a "$userdata_media"/. "$RK_PROJECT_PACKAGE_USERDATA_DIR"/
	fi
}


function __PACKAGE_ROOTFS() {
	if [ ! -d "$RK_PROJECT_PACKAGE_ROOTFS_DIR" ]; then
		msg_error "Build rootfs is not yet complete, packaging cannot proceed!"
		exit 1
	fi

	if [ "$LF_TARGET_ROOTFS" == "buildroot" ] || [ "$LF_TARGET_ROOTFS" == "busybox" ]; then
		build_get_sdk_version
		cat >"$RK_PROJECT_PACKAGE_ROOTFS_DIR/bin/sdkinfo" <<EOF
#!/bin/sh
echo Build Time:  $(date "+%Y-%m-%d-%T")
echo SDK Version: ${GLOBAL_SDK_VERSION}
EOF
		chmod a+x "$RK_PROJECT_PACKAGE_ROOTFS_DIR/bin/sdkinfo"
	fi
	__COPY_FILES "$RK_PROJECT_PATH_MEDIA/root" "$RK_PROJECT_PACKAGE_ROOTFS_DIR"
	__COPY_FILES "$SDK_ROOT_DIR/external" "$RK_PROJECT_PACKAGE_ROOTFS_DIR"

	if [ -d "$RK_PROJECT_PACKAGE_ROOTFS_DIR/usr/share/iqfiles" ]; then
		(
			cd "$RK_PROJECT_PACKAGE_ROOTFS_DIR/etc"
			ln -sf ../usr/share/iqfiles ./
		)
	fi

	if [ -f "$RK_PROJECT_FILE_ROOTFS_SCRIPT" ]; then
		chmod a+x "$RK_PROJECT_FILE_ROOTFS_SCRIPT"
		cp -f "$RK_PROJECT_FILE_ROOTFS_SCRIPT" "$RK_PROJECT_PACKAGE_ROOTFS_DIR/etc/init.d"
	fi
}
