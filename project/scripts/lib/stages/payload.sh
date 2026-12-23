# shellcheck shell=bash
# Payload components consumed by firmware packaging: media libraries and meta data.
# Sourced by project/build.sh.

function build_media() {
	echo "============Start building media============"

	make -j"${RK_JOBS:-1}" -C "${SDK_MEDIA_DIR}"

	finish_build
}


# Kernel modules are a distinct stage between kernel and rootfs/packaging.
function build_meta() {
	msg_info "============Start building meta============"
	if [ -n "$RK_META_SIZE" ]; then
		if [ -d "${PROJECT_TOP_DIR}/make_meta" ]; then
			__meta_param="$RK_META_PARAM $RK_CAMERA_PARAM --meta_part_size=$RK_META_SIZE"
			${PROJECT_TOP_DIR}/make_meta/build_meta.sh $@ \
				--cam_iqfile ${RK_CAMERA_SENSOR_IQFILES} \
				--meta_param $__meta_param \
				--output $RK_PROJECT_OUTPUT_IMAGE \
				--rootfs_dir $RK_PROJECT_PACKAGE_ROOTFS_DIR \
				--media_dir $RK_PROJECT_PATH_MEDIA \
				--pc_tools_dir $RK_PROJECT_PATH_PC_TOOLS \
				--boot_medium $RK_BOOT_MEDIUM \
				--tiny_meta $RK_TINY_META
		fi
	fi
	finish_build
}
