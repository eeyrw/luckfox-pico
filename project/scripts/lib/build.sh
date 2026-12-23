# shellcheck shell=bash
# Shared host build-tool helper; stage implementations live in stages/.
# Sourced by project/build.sh.


function build_tool() {
	local script_dir="$PROJECT_TOP_DIR/scripts"
	test -d "${SDK_SYSDRV_DIR}" && make pctools -C "${SDK_SYSDRV_DIR}"

	cp -fa "$script_dir/mk-fitimage.sh" "$script_dir/compress_tool" \
		"$script_dir/mk-tftp_sd_update.sh" "$RK_PROJECT_PATH_PC_TOOLS"
	finish_build
}
