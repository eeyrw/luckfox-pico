# shellcheck shell=bash
# Common helpers sourced by project/build.sh

unset_board_config() {
	local var
	for var in $(compgen -e); do
		case "$var" in
		RK_* | LF_* | CONFIG_*)
			# Deployment secrets may be supplied through the local environment;
			# write_board_config_mk() deliberately never persists them.
			case "$var" in
			LF_WIFI_SSID | LF_WIFI_PSK) continue ;;
			esac
			unset "$var"
			;;
		esac
	done
}

C_BLACK="\e[30;1m"
C_RED="\e[31;1m"
C_GREEN="\e[32;1m"
C_YELLOW="\e[33;1m"
C_BLUE="\e[34;1m"
C_PURPLE="\e[35;1m"
C_CYAN="\e[36;1m"
C_WHITE="\e[37;1m"
C_NORMAL="\033[0m"

function msg_info() {
	echo -e "${C_GREEN}[$(basename $0):info] $1${C_NORMAL}"
}


function msg_warn() {
	echo -e "${C_YELLOW}[$(basename $0):warn] $1${C_NORMAL}"
}


function msg_error() {
	echo -e "${C_RED}[$(basename $0):error] $1${C_NORMAL}"
}


err_handler() {
	ret=$?
	[ "$ret" -eq 0 ] && return

	msg_error "Running ${FUNCNAME[1]} failed!"
	msg_error "exit code $ret from line ${BASH_LINENO[0]}:"
	msg_info "    $BASH_COMMAND"
	exit $ret
}


# True for block-device boot media where partition images are written directly
# (no UBI layer).
function storage_is_block() {
	case "${RK_BOOT_MEDIUM:-}" in
	emmc | spi_nor | sd_card) return 0 ;;
	*) return 1 ;;
	esac
}

function board_id_from_config_name() {
	local name="$1"
	name="${name#BoardConfig-}"
	name="${name%.mk}"
	printf '%s' "${name:-default}"
}


function board_config_fingerprint() {
	local config_dir inputs_file paths_file config=""
	if [ -n "${RK_OUTPUT_ROOT:-}" ]; then
		config_dir="$RK_OUTPUT_ROOT/config"
	else
		config_dir="$SDK_ROOT_DIR/output/config"
	fi
	inputs_file="$config_dir/inputs.mk"
	paths_file="$config_dir/paths.mk"
	if [ -f "$inputs_file" ] || [ -f "$paths_file" ]; then
		{
			[ -f "$inputs_file" ] && cat "$inputs_file"
			[ -f "$paths_file" ] && cat "$paths_file"
		} | md5sum | awk '{print $1}'
		return 0
	fi
	config="$config_dir/board.mk"
	if [ -f "$config" ]; then
		md5sum "$config" | awk '{print $1}'
	else
		echo "unknown"
	fi
}


function hash_stage_paths() {
	local paths=() existing=() p
	for p in "$@"; do
		[ -e "$p" ] && existing+=("$p")
	done
	if [ "${#existing[@]}" -eq 0 ]; then
		echo "none"
		return 0
	fi
	find "${existing[@]}" -type f -print0 2>/dev/null |
		LC_ALL=C sort -z |
		xargs -0 -r sha256sum 2>/dev/null |
		sha256sum | awk '{print $1}'
}


# Kernel-image inputs only (exclude board DTS and build-dtb.sh): used by the
# fast `dtb` target to prove that the existing kernel image is still current.
function kernel_image_dependency_fingerprint() {
	local project=${PROJECT_TOP_DIR:-${RK_SDK_PROJECT_DIR:-}}
	local solution_kernel_paths=() kernel_config_paths=() s
	[ -n "$project" ] || project="$SDK_ROOT_DIR/project"

	for s in ${RK_SOLUTION_NAMES:-}; do
		solution_kernel_paths+=("$project/solutions/$s/kernel")
	done
	kernel_config_paths=(
		"$project"/boards/*/common/linux/config
		"$project"/boards/*/common/linux/overlay
		"$project"/boards/*/*/linux/config
		"$project"/boards/*/*/linux/overlay
		"$project"/patches/linux
		"$project/scripts/sync-patched-source.sh"
	)
	hash_stage_paths \
		"${kernel_config_paths[@]}" \
		"${solution_kernel_paths[@]}"
}


function stage_dependency_fingerprint() {
	local stage=$1 project=${PROJECT_TOP_DIR:-${RK_SDK_PROJECT_DIR:-}}
	local solution_kernel_paths=() solution_rootfs_paths=() solution_module_paths=() s
	local kernel_config_paths=() paths=()
	[ -n "$project" ] || project="$SDK_ROOT_DIR/project"

	for s in ${RK_SOLUTION_NAMES:-}; do
		solution_kernel_paths+=("$project/solutions/$s/kernel")
		solution_rootfs_paths+=("$project/solutions/$s/rootfs" "$project/solutions/$s/modules" "$project/solutions/$s/hooks")
		solution_module_paths+=("$project/solutions/$s/modules")
		for extra in buildroot scripts; do
			[ -d "$project/solutions/$s/$extra" ] && solution_rootfs_paths+=("$project/solutions/$s/$extra")
		done
	done

	# Inputs shared by kernel and out-of-tree module builds.
	kernel_config_paths=(
		"$project"/boards/*/common/linux/config
		"$project"/boards/*/common/linux/overlay
		"$project"/boards/*/*/linux/config
		"$project"/boards/*/*/linux/overlay
		"$project"/patches/linux
		"$project/scripts/sync-patched-source.sh"
	)

	case "$stage" in
	uboot)
		paths=(
			"$project"/boards/*/common/uboot
			"$project"/boards/*/*/uboot
			"$project"/patches/uboot
			"$project/scripts/build-dtb.sh"
			"$project/scripts/sync-patched-source.sh"
		)
		;;
	kernel)
		paths=(
			"$project"/boards/*/common/dts
			"$project"/boards/*/*/dts
			"${kernel_config_paths[@]}"
			"$project/scripts/build-dtb.sh"
			"${solution_kernel_paths[@]}"
		)
		;;
	rootfs)
		paths=(
			"$project"/buildroot
			"$project"/rootfs/overlays
			"$project"/patches/buildroot
			"$project/scripts/merge-buildroot-fragments.sh"
			"${solution_rootfs_paths[@]}"
		)
		# Legacy BusyBox/fastboot/recovery targets also consume boardtools and
		# the shared legacy rootfs skeleton.
		if [ "${LF_TARGET_ROOTFS:-}" = "busybox" ]; then
			paths+=(
				"$SDK_ROOT_DIR"/sysdrv/tools/board
				"$SDK_ROOT_DIR/sysdrv/legacy/rootfs.mk"
			)
		fi
		;;
	media)
		paths=(
			"$SDK_ROOT_DIR"/media/Makefile
			"$SDK_ROOT_DIR"/media/Makefile.param
			"$SDK_ROOT_DIR"/media/cfg/cfg.mk
			"$SDK_ROOT_DIR"/media/*/Makefile
		)
		;;
	driver)
		paths=(
			"${kernel_config_paths[@]}"
			"${solution_kernel_paths[@]}"
			"${solution_module_paths[@]}"
			"$SDK_ROOT_DIR/sysdrv/drv_ko"
		)
		;;
	*)
		echo "none"
		return 0
		;;
	esac
	hash_stage_paths "${paths[@]}"
}


function remove_stage_stamps() {
	local stage
	[ -n "${RK_PROJECT_OUTPUT:-}" ] || return 0
	for stage in "$@"; do
		rm -f "$RK_PROJECT_OUTPUT/stamps/$stage.stamp"
	done
}


function write_stage_stamp() {
	local stage="$1" stamp_dir cfg deps image_deps
	[ -n "$RK_PROJECT_OUTPUT" ] || return 0
	stamp_dir="$RK_PROJECT_OUTPUT/stamps"
	mkdir -p "$stamp_dir"
	cfg=$(board_config_fingerprint)
	deps=$(stage_dependency_fingerprint "$stage")
	printf '%s %s\n' "$cfg" "$deps" >"$stamp_dir/$stage.stamp"
	if [ "$stage" = "kernel" ]; then
		image_deps=$(kernel_image_dependency_fingerprint)
		printf '%s %s\n' "$cfg" "$image_deps" >"$stamp_dir/kernel-image.stamp"
	fi
}


function kernel_image_artifact() {
	local boot_dir="$RK_WORK_DIR/objs_kernel/arch/${RK_ARCH:-arm}/boot"
	case "${RK_ARCH:-arm}" in
	arm64) printf '%s\n' "$boot_dir/Image" ;;
	*) printf '%s\n' "$boot_dir/zImage" ;;
	esac
}


function kernel_image_stamp_is_current() {
	local stamp_file="$RK_PROJECT_OUTPUT/stamps/kernel-image.stamp"
	local current_cfg recorded_cfg recorded_deps
	current_cfg=$(board_config_fingerprint)
	[ -f "$stamp_file" ] || return 1
	read -r recorded_cfg recorded_deps <"$stamp_file" || true
	[ "$recorded_cfg" = "$current_cfg" ] || return 1
	[ "$recorded_deps" = "$(kernel_image_dependency_fingerprint)" ] || return 1
	return 0
}


# The fast DTB-only path may refresh the kernel stage stamp only when the
# kernel image itself is still up to date with its config/source inputs.
function check_kernel_image_stamp() {
	local stamp_file="$RK_PROJECT_OUTPUT/stamps/kernel-image.stamp"
	local current_cfg recorded_cfg recorded_deps
	current_cfg=$(board_config_fingerprint)
	if [ ! -f "$stamp_file" ]; then
		msg_error "No kernel image build stamp found; run ./build.sh kernel first"
		return 1
	fi
	read -r recorded_cfg recorded_deps <"$stamp_file" || true
	if [ "$recorded_cfg" != "$current_cfg" ]; then
		msg_error "Board configuration changed since the last kernel build; run ./build.sh kernel first"
		return 1
	fi
	if [ "$recorded_deps" != "$(kernel_image_dependency_fingerprint)" ]; then
		msg_error "Kernel image inputs changed since the last kernel build; run ./build.sh kernel first"
		return 1
	fi
	return 0
}


function check_stage_stamps() {
	local stage stamp_file recorded_cfg recorded_deps current expected_deps failed=0
	current=$(board_config_fingerprint)
	for stage in "$@"; do
		stamp_file="$RK_PROJECT_OUTPUT/stamps/$stage.stamp"
		if [ ! -f "$stamp_file" ]; then
			msg_error "No successful '$stage' build stamp found; run ./build.sh $stage first"
			failed=1
			continue
		fi
		read -r recorded_cfg recorded_deps <"$stamp_file" || true
		expected_deps=$(stage_dependency_fingerprint "$stage")
		if [ "$recorded_cfg" != "$current" ]; then
			msg_error "'$stage' was built with a different board configuration; run ./build.sh $stage before packaging"
			failed=1
		elif [ "$recorded_deps" != "$expected_deps" ]; then
			msg_error "'$stage' inputs changed since the last build; run ./build.sh $stage before packaging"
			failed=1
		fi
	done
	[ "$failed" -eq 0 ]
}


function finish_build() {
	local _caller="${FUNCNAME[1]}" _stage
	case "$_caller" in
	build_uboot) _stage=uboot ;;
	build_kernel) _stage=kernel ;;
	build_dtb) _stage=kernel ;;
	build_rootfs) _stage=rootfs ;;
	build_media) _stage=media ;;
	build_driver | build_modules) _stage=driver ;;
	build_sysdrv) _stage=sysdrv ;;
	build_recovery) _stage=recovery ;;
	build_env) _stage=env ;;
	build_meta) _stage=meta ;;
	build_firmware) _stage=firmware ;;
	build_tool) _stage=tool ;;
	build_ota) _stage=ota ;;
	build_updateimg) _stage=updateimg ;;
	build_save) _stage=save ;;
	esac
	[ -n "${_stage:-}" ] && write_stage_stamp "$_stage"
	msg_info "Running ${_caller} succeeded."
	cd "$PROJECT_TOP_DIR"
}


# Compute board-scoped build directories under output/boards/<board-id>
# without touching the filesystem. Used by read-only commands as well.
configure_board_output_paths() {
	local board_id="${RK_BOARD_ID:-}"
	if [ -z "$board_id" ]; then
		board_id=$(board_id_from_config_name "${RK_BOARD_CONFIG_NAME:-}")
	fi
	[ -n "$board_id" ] || board_id="default"

	export RK_BOARD_ID="$board_id"
	export RK_OUTPUT_ROOT="${RK_OUTPUT_ROOT:-$SDK_ROOT_DIR/output/boards/$RK_BOARD_ID}"
	export RK_BUILD_DIR="$RK_OUTPUT_ROOT/build"
	export RK_WORK_DIR="${RK_WORK_DIR:-$RK_BUILD_DIR/work}"
	export SYSDRV_OUT_DIR="$RK_WORK_DIR/sysdrv"
	export SYSDRV_KERNEL_OBJS_BASE="$RK_WORK_DIR"
	export BUILDROOT_DIR="$RK_BUILD_DIR/buildroot"
	export RK_MEDIA_OUTPUT="$RK_WORK_DIR/media"
}


# Prepare board-scoped output directories and compatibility symlinks.
prepare_board_output_layout() {
	configure_board_output_paths

	mkdir -p "$RK_OUTPUT_ROOT" "$RK_BUILD_DIR" "$RK_WORK_DIR" \
		"$RK_PROJECT_STAGE_DIR" "$SDK_ROOT_DIR/output/boards"
	mkdir -p "$RK_OUTPUT_ROOT/image" "$RK_OUTPUT_ROOT/config"

	local name real link target
	for name in work out buildroot; do
		real="$RK_OUTPUT_ROOT/$name"
		if [ -e "$real" ] && [ ! -L "$real" ]; then
			msg_error "Legacy non-symlink directory found: $real; move it under build/ or remove it"
			exit 1
		fi
		mkdir -p "$RK_BUILD_DIR/$name"
		ln -sfn "build/$name" "$real"
	done

	for name in out image config; do
		link="$SDK_ROOT_DIR/output/$name"
		target="$RK_OUTPUT_ROOT/$name"
		if [ -e "$link" ] && [ ! -L "$link" ]; then
			msg_error "Legacy non-symlink directory found: $link; remove it before building"
			exit 1
		fi
		if [ "$name" != out ]; then
			mkdir -p "$target"
		fi
		ln -sfn "boards/$RK_BOARD_ID/$name" "$link"
	done
	ln -sfn "boards/$RK_BOARD_ID" "$SDK_ROOT_DIR/output/current"
}

# Variables which are derived paths/internal build state, rather than user or
# board/solution configuration inputs.
function config_var_is_derived() {
	case "$1" in
	RK_PROJECT_* | RK_OUTPUT_ROOT | RK_BUILD_DIR | RK_WORK_DIR | RK_MEDIA_OUTPUT | \
		RK_BOARD_ID | RK_BOARD_CONFIG_NAME | RK_LIBC_TYPE | RK_JOBS | \
		RK_BUILD_VERSION_TYPE | RK_PARTITION_CMD_IN_ENV | \
		RK_PARTITION_FS_TYPE_CFG | RK_PARTITION_ARGS | RK_PROJECT_ROOTFS_TYPE | \
		RK_PROJECT_OEM_FS_TYPE | RK_SDK_PROJECT_DIR | SYSDRV_* | BUILDROOT_DIR)
		return 0
		;;
	*)
		return 1
		;;
	esac
}


# Resolve one board/vendor config fragment using the same precedence as the
# Make resolver: absolute -> project-relative -> board dirs -> vendor configs.
resolve_fragment_path() {
	local kind=$1 fragment=$2 vendor_dir=$3 path
	case "$fragment" in
	/*)
		printf '%s\n' "$fragment"
		return 0
		;;
	esac
	path="$SDK_ROOT_DIR/project/$fragment"
	if [ ! -f "$path" ]; then
		path=$(find "$SDK_ROOT_DIR/project/boards" -type f \
			-path "*/${kind}/config/$fragment" -print -quit 2>/dev/null || true)
	fi
	[ -n "$path" ] || path="$vendor_dir/$fragment"
	printf '%s\n' "$path"
}

write_fragment_list() {
	local kind=$1 output=$2 vendor_dir=$3 fragments=$4 fragment
	: >"$output"
	for fragment in $fragments; do
		resolve_fragment_path "$kind" "$fragment" "$vendor_dir" >>"$output"
	done
}


# Export the effective shell configuration in GNU Make syntax so subsystem
# Makefiles can be invoked directly without silently falling back to their
# built-in defaults.
#
# Output is split into:
#   inputs.mk   - stable BoardConfig/storage/feature/solution inputs
#   paths.mk    - derived output paths, staging paths and internal state
#   board.mk    - compatibility aggregator including the two files above
#   resolved.mk - full expanded snapshot for review/debug
write_board_config_mk() {
	local config_dir board_file inputs_file paths_file resolved_file
	local tmp_board tmp_inputs tmp_paths tmp_resolved
	local name value escaped target_tmp

	config_dir="${RK_OUTPUT_ROOT:-$SDK_ROOT_DIR/output}/config"
	board_file="${config_dir}/board.mk"
	inputs_file="${config_dir}/inputs.mk"
	paths_file="${config_dir}/paths.mk"
	resolved_file="${config_dir}/resolved.mk"
	tmp_board="${board_file}.tmp.$$"
	tmp_inputs="${inputs_file}.tmp.$$"
	tmp_paths="${paths_file}.tmp.$$"
	tmp_resolved="${resolved_file}.tmp.$$"

	mkdir -p "$config_dir"
	{
		echo "# Auto-generated by project/build.sh. Do not edit."
		echo "# Stable configuration inputs (BoardConfig/boards/profiles/features/solutions)."
		echo "# Source: ${RK_PROJECT_BOARD_CONFIG:-unknown}"
		echo
	} >"$tmp_inputs"
	{
		echo "# Auto-generated by project/build.sh. Do not edit."
		echo "# Derived paths, staging locations and internal build state."
		echo "# Source: ${RK_PROJECT_BOARD_CONFIG:-unknown}"
		echo
	} >"$tmp_paths"
	{
		echo "# Auto-generated by project/build.sh. Do not edit."
		echo "# Source: ${RK_PROJECT_BOARD_CONFIG:-unknown}"
		echo
	} >"$tmp_resolved"

	for name in $(compgen -e | LC_ALL=C sort); do
		case "$name" in
		RK_* | LF_* | CONFIG_* | SYSDRV_* | BUILDROOT_DIR) ;;
		*) continue ;;
		esac
		# Never persist Wi-Fi credentials into build output.
		case "$name" in
		LF_WIFI_PSK | LF_WIFI_SSID) continue ;;
		esac
		value="${!name}"
		escaped="${value//\\/\\\\}"
		escaped="${escaped//\$/\$\$}"
		escaped="${escaped//#/\\#}"
		if config_var_is_derived "$name"; then
			target_tmp="$tmp_paths"
		else
			target_tmp="$tmp_inputs"
		fi
		# Use conditional assignment so an active build.sh environment or
		# command-line override always wins over the generated fallback.
		printf '%s ?= %s\nexport %s\n' "$name" "$escaped" "$name" >>"$target_tmp"
		printf '%s ?= %s\nexport %s\n' "$name" "$escaped" "$name" >>"$tmp_resolved"
	done

	cat >"$tmp_board" <<'EOF'
# Auto-generated by project/build.sh. Do not edit.
# Compatibility aggregator for direct make invocations.
# Stable inputs live in inputs.mk; derived paths/internal state live in paths.mk.
_board_config_dir := $(patsubst %/,%,$(dir $(lastword $(MAKEFILE_LIST))))
include $(_board_config_dir)/inputs.mk
include $(_board_config_dir)/paths.mk
EOF

	mv -f "$tmp_board" "$board_file"
	mv -f "$tmp_inputs" "$inputs_file"
	mv -f "$tmp_paths" "$paths_file"
	mv -f "$tmp_resolved" "$resolved_file"

	# Materialized lists for review/debug.
	write_fragment_list linux "${config_dir}/linux.fragments" \
		"$SDK_ROOT_DIR/sysdrv/source/kernel/arch/${RK_ARCH:-arm}/configs" \
		"${RK_KERNEL_DEFCONFIG_FRAGMENT:-}"
	write_fragment_list uboot "${config_dir}/uboot.fragments" \
		"$SDK_ROOT_DIR/sysdrv/source/uboot/u-boot/configs" \
		"${RK_UBOOT_DEFCONFIG_FRAGMENT:-}"
	: >"${config_dir}/rootfs.overlays"
	for path in ${RK_POST_OVERLAY:-}; do
		echo "$path" >>"${config_dir}/rootfs.overlays"
	done
	{
		echo "target: ${RK_BOARD_CONFIG_NAME:-unknown}"
		echo "source: ${RK_PROJECT_BOARD_CONFIG:-unknown}"
		if [ -f "$SDK_ROOT_DIR/project/targets/${RK_BOARD_CONFIG_NAME:-}" ]; then
			grep -m1 '^load_board_config_model ' "$SDK_ROOT_DIR/project/targets/${RK_BOARD_CONFIG_NAME}" || true
		fi
		echo "kernel_dts: ${RK_KERNEL_DTS:-}"
		echo "kernel_defconfig: ${RK_KERNEL_DEFCONFIG:-}"
		echo "kernel_fragments: ${RK_KERNEL_DEFCONFIG_FRAGMENT:-}"
		echo "solutions: ${RK_SOLUTION_NAMES:-}"
		echo "solution_kernel_patches: ${RK_SOLUTION_KERNEL_PATCH_DIRS:-}"
		echo "kernel_source_overlays: ${RK_KERNEL_SOURCE_OVERLAYS:-}"
		echo "solution_kernel_source_overlays: ${RK_SOLUTION_KERNEL_SOURCE_OVERLAYS:-}"
		echo "solution_dts_fragments: ${RK_SOLUTION_DTS_FRAGMENTS:-}"
		echo "buildroot_fragments: ${RK_BUILDROOT_FRAGMENTS:-}"
		echo "solution_buildroot_fragments: ${RK_SOLUTION_BUILDROOT_FRAGMENTS:-}"
		echo "solution_module_loader: ${RK_SOLUTION_MODULE_LOADER:-}"
		echo "solution_apps: ${RK_SOLUTION_APPS:-}"
		echo "uboot_defconfig: ${RK_UBOOT_DEFCONFIG:-}"
		echo "uboot_fragments: ${RK_UBOOT_DEFCONFIG_FRAGMENT:-}"
		echo "rootfs_overlays: ${RK_POST_OVERLAY:-}"
		echo "partition_cmd: ${RK_PARTITION_CMD_IN_ENV:-}"
		echo "partition_fs: ${RK_PARTITION_FS_TYPE_CFG:-}"
		echo "partition_table: ${RK_PARTITION_TABLE:-}"
		echo "config_inputs: inputs.mk"
		echo "config_paths: paths.mk"
	} >"${config_dir}/manifest.txt"
}


function check_config() {
	local var missing=""
	for var in "$@"; do
		[[ -n "${!var:-}" ]] || missing="$missing $var"
	done

	[[ -z "$missing" ]] && return 0

	msg_info "Skipping ${FUNCNAME[1]} for missing configs:$missing."
	return 1
}

