# shellcheck shell=bash
# Common helpers sourced by project/build.sh

unset_board_config() {
	local var
	for var in $(compgen -e); do
		case "$var" in
		RK_* | LF_* | CONFIG_*) unset "$var" ;;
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


function board_id_from_config_name() {
	local name="$1"
	name="${name#BoardConfig-}"
	name="${name%.mk}"
	printf '%s' "${name:-default}"
}


function board_config_fingerprint() {
	local config=""
	if [ -n "${RK_OUTPUT_ROOT:-}" ]; then
		config="$RK_OUTPUT_ROOT/config/board.mk"
	fi
	[ -n "$config" ] || config="$SDK_ROOT_DIR/output/config/board.mk"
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


function stage_dependency_fingerprint() {
	local stage=$1 project=${RK_PROJECT_TOP_DIR:-${RK_SDK_PROJECT_DIR:-}}
	[ -n "$project" ] || project="$SDK_ROOT_DIR/project"

	case "$stage" in
	uboot)
		hash_stage_paths \
			"$project"/boards/*/common/uboot \
			"$project"/boards/*/*/uboot \
			"$project"/patches/uboot
		;;
	kernel)
		hash_stage_paths \
			"$project"/boards/*/common/dts \
			"$project"/boards/*/*/dts \
			"$project"/boards/*/common/linux/config \
			"$project"/boards/*/*/linux/config \
			"$project"/patches/linux
		;;
	rootfs)
		hash_stage_paths \
			"$project"/buildroot \
			"$project"/rootfs/overlays \
			"$project"/patches/buildroot
		;;
	media)
		hash_stage_paths \
			"$project"/patches/media \
			"$SDK_ROOT_DIR"/media/Makefile \
			"$SDK_ROOT_DIR"/media/Makefile.param \
			"$SDK_ROOT_DIR"/media/*/Makefile
		;;
	*)
		echo "none"
		;;
	esac
}


function write_stage_stamp() {
	local stage="$1" stamp_dir cfg deps
	[ -n "$RK_PROJECT_OUTPUT" ] || return 0
	stamp_dir="$RK_PROJECT_OUTPUT/stamps"
	mkdir -p "$stamp_dir"
	cfg=$(board_config_fingerprint)
	deps=$(stage_dependency_fingerprint "$stage")
	printf '%s %s\n' "$cfg" "$deps" >"$stamp_dir/$stage.stamp"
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
	build_rootfs) _stage=rootfs ;;
	build_media) _stage=media ;;
	build_driver) _stage=driver ;;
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
	cd $PROJECT_TOP_DIR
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


# Prepare per-board output directories under output/boards/<board-id> while
# keeping output/{out,image,config} as stable compatibility symlinks. Legacy
# flat output directories are migrated to the board recorded by the existing
# .BoardConfig.mk so an explicit --board build cannot adopt another board's
# artifacts.
prepare_board_output_layout() {
	local name link target legacy backup
	local legacy_id legacy_root legacy_work legacy_buildroot

	configure_board_output_paths

	legacy_id="${LEGACY_BOARD_ID:-${RK_LEGACY_BOARD_ID:-$RK_BOARD_ID}}"
	legacy_root="$SDK_ROOT_DIR/output/boards/$legacy_id"
	legacy_work="$legacy_root/build/work"
	legacy_buildroot="$legacy_root/build/buildroot"

	mkdir -p "$RK_OUTPUT_ROOT" "$RK_BUILD_DIR" "$SDK_ROOT_DIR/output/boards"

	# Move real board directories under build/ and keep board-root links for
	# old tooling and for Buildroot trees that embedded their original path.
	local build_names=(work out buildroot)
	for name in "${build_names[@]}"; do
		local real="$RK_OUTPUT_ROOT/$name"
		local moved="$RK_BUILD_DIR/$name"
		if [ -e "$real" ] && [ ! -L "$real" ]; then
			if [ ! -e "$moved" ] || [ -z "$(ls -A "$moved" 2>/dev/null)" ]; then
				[ -d "$moved" ] && rmdir "$moved"
				mv "$real" "$moved"
			else
				local backup="$RK_BUILD_DIR/${name}.legacy.$(date +%s)"
				msg_warn "Migrating legacy board/$name to $backup"
				mv "$real" "$backup"
			fi
		fi
		if [ "$name" = out ] && [ -d "$moved" ]; then
			# Old mirror directories were superseded by build/work and stage/.
			rm -rf "$moved/sysdrv_out" "$moved/media_out" "$moved/oem" \
				"$moved/userdata" "$moved/app_out" "$moved"/rootfs_*
		fi
		mkdir -p "$moved"
		[ -L "$real" ] || ln -sfn "build/$name" "$real"
	done
	mkdir -p "$RK_WORK_DIR"

	for name in out image config; do
		link="$SDK_ROOT_DIR/output/$name"
		target="$RK_OUTPUT_ROOT/$name"
		if [ -e "$link" ] && [ ! -L "$link" ]; then
			local legacy_target="$legacy_root/$name"
			if [ ! -e "$legacy_target" ]; then
				mkdir -p "$(dirname "$legacy_target")"
				mv "$link" "$legacy_target"
			else
				backup="$RK_OUTPUT_ROOT/${name}.legacy.$(date +%s)"
				msg_warn "Migrating legacy output/$name to $backup"
				mv "$link" "$backup"
			fi
		fi
		mkdir -p "$target"
		ln -sfn "boards/$RK_BOARD_ID/$name" "$link"
	done
	ln -sfn "boards/$RK_BOARD_ID" "$SDK_ROOT_DIR/output/current"

	# One-time migration of legacy shared build directories into the legacy
	# board's build workspace so existing build artifacts are not lost.
	if [ -d "$SDK_SYSDRV_DIR/out" ] && [ ! -L "$SDK_SYSDRV_DIR/out" ] &&
		[ ! -e "$legacy_work/sysdrv" ]; then
		mkdir -p "$legacy_work"
		mv "$SDK_SYSDRV_DIR/out" "$legacy_work/sysdrv"
	fi
	for legacy in "$SDK_SYSDRV_DIR"/source/objs_kernel*; do
		[ -d "$legacy" ] || continue
		name=$(basename "$legacy")
		[ -e "$legacy_work/$name" ] || {
			mkdir -p "$legacy_work"
			mv "$legacy" "$legacy_work/$name"
		}
	done
	for legacy in "$SDK_SYSDRV_DIR"/source/buildroot/buildroot-*; do
		[ -d "$legacy" ] && [ ! -L "$legacy" ] || continue
		name=$(basename "$legacy")
		if [ ! -e "$legacy_buildroot/$name" ]; then
			mkdir -p "$legacy_buildroot"
			mv "$legacy" "$legacy_buildroot/$name"
			# Buildroot embeds its original TOPDIR in generated host tools
			# (e.g. output/host/bin/fakeroot). Keep the old path resolvable
			# solely for migrated legacy trees; fresh builds do not use it.
			mkdir -p "$SDK_SYSDRV_DIR/source/buildroot"
			mkdir -p "$legacy_root/build"
			[ -e "$legacy_root/buildroot" ] || mkdir -p "$legacy_root/buildroot"
			ln -sfn "$legacy_buildroot/$name" "$SDK_SYSDRV_DIR/source/buildroot/$name"
			if [ -d "$legacy_root/buildroot" ] && [ ! -L "$legacy_root/buildroot" ] && [ -z "$(ls -A "$legacy_root/buildroot" 2>/dev/null)" ]; then
				rmdir "$legacy_root/buildroot"
			fi
			[ -e "$legacy_root/buildroot" ] || ln -sfn "build/buildroot" "$legacy_root/buildroot"
		fi
	done
	if [ -d "$SDK_MEDIA_DIR/out" ] && [ ! -L "$SDK_MEDIA_DIR/out" ] &&
		[ ! -e "$legacy_work/media" ]; then
		mkdir -p "$legacy_work"
		mv "$SDK_MEDIA_DIR/out" "$legacy_work/media"
	fi
}


# Export the effective shell configuration in GNU Make syntax so subsystem
# Makefiles can be invoked directly without silently falling back to their
# built-in defaults.
write_board_config_mk() {
	local config_dir out_file tmp_file name value escaped
	config_dir="${RK_OUTPUT_ROOT:-$SDK_ROOT_DIR/output}/config"
	out_file="${config_dir}/board.mk"
	tmp_file="${out_file}.tmp.$$"

	mkdir -p "$config_dir"
	{
		echo "# Auto-generated by project/build.sh. Do not edit."
		echo "# Source: ${RK_PROJECT_BOARD_CONFIG:-unknown}"
		echo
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
			# Use conditional assignment so an active build.sh environment or
			# command-line override always wins over the generated fallback.
			printf '%s ?= %s\nexport %s\n' "$name" "$escaped" "$name"
		done
	} >"$tmp_file"
	mv -f "$tmp_file" "$out_file"
	cp -f "$out_file" "${config_dir}/resolved.mk"

	# Materialized lists for review/debug (same semantics as sysdrv/mk/config.mk).
	local fragment path
	: >"${config_dir}/linux.fragments"
	for fragment in ${RK_KERNEL_DEFCONFIG_FRAGMENT:-}; do
		path=$(find "$SDK_ROOT_DIR/project/boards" -type f -path "*/linux/config/$fragment" -print -quit 2>/dev/null || true)
		[ -n "$path" ] || path="$SDK_ROOT_DIR/sysdrv/source/kernel/arch/arm/configs/$fragment"
		echo "$path" >>"${config_dir}/linux.fragments"
	done
	: >"${config_dir}/uboot.fragments"
	for fragment in ${RK_UBOOT_DEFCONFIG_FRAGMENT:-}; do
		path=$(find "$SDK_ROOT_DIR/project/boards" -type f -path "*/uboot/config/$fragment" -print -quit 2>/dev/null || true)
		[ -n "$path" ] || path="$SDK_ROOT_DIR/sysdrv/source/uboot/u-boot/configs/$fragment"
		echo "$path" >>"${config_dir}/uboot.fragments"
	done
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
		echo "uboot_defconfig: ${RK_UBOOT_DEFCONFIG:-}"
		echo "uboot_fragments: ${RK_UBOOT_DEFCONFIG_FRAGMENT:-}"
		echo "rootfs_overlays: ${RK_POST_OVERLAY:-}"
		echo "partition_cmd: ${RK_PARTITION_CMD_IN_ENV:-}"
		echo "partition_fs: ${RK_PARTITION_FS_TYPE_CFG:-}"
		echo "partition_table: ${RK_PARTITION_TABLE:-}"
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

