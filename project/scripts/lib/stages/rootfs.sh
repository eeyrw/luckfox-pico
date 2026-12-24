# shellcheck shell=bash
# Root filesystem stage: stage sysdrv rootfs tree and re-apply overlays.
# Sourced by project/build.sh.

function stage_rootfs_tree() {
	local src=$1 dest=$2

	if [ ! -d "$src" ]; then
		msg_error "Rootfs source directory not found: $src"
		exit 1
	fi
	rm -rf "$dest"
	mkdir -p "$dest"
	cp -a "$src"/. "$dest"/
	msg_info "Rootfs staged to: $dest"
}
function build_rootfs() {
	check_config RK_BOOT_MEDIUM || return 0

	make rootfs -C "${SDK_SYSDRV_DIR}"
	__SHOW_ACTIVE_CONFIG

	local rootfs_src="${SYSDRV_DIR_OUT_ROOTFS:-${SYSDRV_OUT_DIR}/rootfs_${RK_LIBC_TYPE}_${RK_CHIP}}"
	local rootfs_out_dir="$RK_PROJECT_STAGE_DIR/rootfs"

	mkdir -p "$RK_PROJECT_OUTPUT"
	stage_rootfs_tree "$rootfs_src" "$rootfs_out_dir"
	# sysdrv boardtools may install vendor files after Buildroot's post-build
	# hook has run; re-apply project/solution overlays on the staged rootfs so
	# BoardConfig-selected overlays remain authoritative.
	if [ -n "${RK_POST_OVERLAY:-}" ]; then
		"$BUILDROOT_EXTERNAL_DIR/board/luckfox/post-build.sh" "$rootfs_out_dir"
	fi
	msg_info "Add custom files before running firmware packaging if needed."
	finish_build
}
