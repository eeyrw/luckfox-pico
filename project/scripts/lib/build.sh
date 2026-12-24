# shellcheck shell=bash
# Shared host build-tool helpers; stage implementations live in stages/.
# Sourced by project/build.sh.

# Host scripts copied into the board-local sysdrv/bin/pc directory. Keep this
# list as the single source of truth so editing a project or pc helper script
# is picked up by the next packaging command instead of leaving a stale copy.
PC_MANAGED_SCRIPTS=(
	"$PROJECT_TOP_DIR/scripts/mk-fitimage.sh"
	"$PROJECT_TOP_DIR/scripts/compress_tool"
	"$PROJECT_TOP_DIR/scripts/mk-tftp_sd_update.sh"
	"$SDK_SYSDRV_DIR/tools/pc/uboot_tools/mkimage"
	"$SDK_SYSDRV_DIR/tools/pc/uboot_tools/mkenvimage"
	"$SDK_SYSDRV_DIR/tools/pc/e2fsprogs/mkfs_ext4.sh"
	"$SDK_SYSDRV_DIR/tools/pc/mtd-utils/mkfs_jffs2.sh"
	"$SDK_SYSDRV_DIR/tools/pc/mtd-utils/mkfs_ubi.sh"
	"$SDK_SYSDRV_DIR/tools/pc/mksquashfs/mkfs_squashfs.sh"
	"$SDK_SYSDRV_DIR/tools/pc/erofs-utils/mkfs_erofs.sh"
	"$SDK_SYSDRV_DIR/tools/pc/genromfs/mkfs_romfs.sh"
	"$SDK_SYSDRV_DIR/tools/pc/initramfs/mkfs_initramfs.sh"
)

# Derive required tools from the managed file list so adding/removing a
# copied host tool cannot leave the two lists out of sync.
PC_REQUIRED_TOOLS=()
for _pc_src in "${PC_MANAGED_SCRIPTS[@]}"; do
	PC_REQUIRED_TOOLS+=("${_pc_src##*/}")
done
unset _pc_src


function sync_pc_scripts() {
	local dest="${RK_PROJECT_PATH_PC_TOOLS:-}" src name
	[ -n "$dest" ] || {
		msg_error "RK_PROJECT_PATH_PC_TOOLS is not set"
		return 1
	}
	mkdir -p "$dest"
	for src in "${PC_MANAGED_SCRIPTS[@]}"; do
		name=$(basename "$src")
		[ -f "$src" ] || {
			msg_error "Managed host tool script not found: $src"
			return 1
		}
		if [ ! -f "$dest/$name" ] || ! cmp -s "$src" "$dest/$name"; then
			cp -fa "$src" "$dest/$name"
		fi
	done
}


function build_tool() {
	test -d "$SDK_SYSDRV_DIR" && make pctools -C "$SDK_SYSDRV_DIR"
	sync_pc_scripts
	finish_build
}


# Ensure the board-local pc tools exist and that managed shell scripts are in
# sync with their sources. This keeps direct `firmware`/`recovery` invocations
# from silently executing an old copied helper script.
function ensure_pc_tools() {
	local dest="${RK_PROJECT_PATH_PC_TOOLS:-}" tool
	[ -n "$dest" ] || {
		msg_error "RK_PROJECT_PATH_PC_TOOLS is not set"
		return 1
	}
	for tool in "${PC_REQUIRED_TOOLS[@]}"; do
		if [ ! -f "$dest/$tool" ]; then
			build_tool
			return 0
		fi
	done
	sync_pc_scripts
}
