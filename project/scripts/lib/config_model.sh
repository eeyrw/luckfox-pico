#!/bin/bash
# Layered board configuration loader used by project/targets/*.mk.
#
# Load order (later layers override earlier ones):
#   SoC common -> board -> storage -> rootfs/product -> features
# Targets may then load one or more full-stack application solutions:
#   load_solution <name>
# and finally apply a small number of explicit target overrides.

CONFIG_MODEL_DIR=$(cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../.." && pwd)
SOLUTIONS_DIR="$CONFIG_MODEL_DIR/solutions"
SOLUTION_NAME=""
SOLUTION_DIR=""

append_var() {
	local name=$1 value=$2 current
	current=${!name:-}
	if [ -n "$current" ]; then
		export "$name=$current $value"
	else
		export "$name=$value"
	fi
}

# Add a project-owned Buildroot config fragment (relative to project/ unless
# absolute).  Fragments are merged after the selected Buildroot defconfig and
# before solution fragments, allowing storage/rootfs/feature profiles to pull
# standard Buildroot packages without editing the base defconfigs.
project_add_buildroot_fragment() {
	local rel=$1 path
	[ -n "$rel" ] || {
		echo "config_model: project_add_buildroot_fragment requires a path" >&2
		return 1
	}
	case "$rel" in
	/*) path=$rel ;;
	*) path="$CONFIG_MODEL_DIR/$rel" ;;
	esac
	[ -f "$path" ] || {
		echo "config_model: Buildroot fragment not found: $path" >&2
		return 1
	}
	append_var RK_BUILDROOT_FRAGMENTS "$rel"
}

# Board switches RK_ENABLE_* select optional Buildroot packages the same way
# sysdrv/cfg/package.mk selected sysdrv/tools/board tools.  Defaults match the
# historical boardtools defaults (gdb enabled, optional tools disabled).
load_buildroot_tool_fragments() {
	[ "${LF_TARGET_ROOTFS:-}" = "buildroot" ] || return 0

	case "${RK_ENABLE_GDB:-y}" in
	n | N) ;;
	*) project_add_buildroot_fragment "buildroot/configs/fragments/gdb.config" || return 1 ;;
	esac

	case "${RK_ENABLE_ADBD:-y}" in
	n | N) ;;
	*) project_add_buildroot_fragment "buildroot/configs/fragments/android-tools.config" || return 1 ;;
	esac

	if [ "${RK_ENABLE_ROCKCHIP_TEST:-n}" = "y" ]; then
		project_add_buildroot_fragment "buildroot/configs/fragments/memtester.config" || return 1
		project_add_buildroot_fragment "buildroot/configs/fragments/rockchip-test.config" || return 1
	fi

	if [ "${RK_ENABLE_OTA:-n}" = "y" ]; then
		project_add_buildroot_fragment "buildroot/configs/fragments/rk-ota.config" || return 1
	fi

	# Boardtools built idb_bootconfig only for RV1106/RV1103 SPI NOR targets.
	# Historically both RV1103 and RV1106 boards export RK_CHIP=rv1106.
	if [ "${RK_BOOT_MEDIUM:-}" = "spi_nor" ] && [ "${RK_CHIP:-}" = "rv1106" ]; then
		project_add_buildroot_fragment "buildroot/configs/fragments/idb-bootconfig.config" || return 1
	fi

	for spec in \
		"RK_ENABLE_SYSSTAT:sysstat" \
		"RK_ENABLE_FIO:fio" \
		"RK_ENABLE_I2C_TOOLS:i2c-tools" \
		"RK_ENABLE_STRACE:strace" \
		"RK_ENABLE_EXFATPROGS:exfatprogs"; do
		local switch=${spec%%:*} frag=${spec##*:}
		if [ "${!switch:-n}" = "y" ]; then
			project_add_buildroot_fragment "buildroot/configs/fragments/${frag}.config" || return 1
		fi
	done
}

source "$CONFIG_MODEL_DIR/profiles/storage.mk"
source "$CONFIG_MODEL_DIR/profiles/system.mk"
source "$CONFIG_MODEL_DIR/profiles/features.mk"

# Solution contribution helpers. Paths passed by solution.mk are relative to
# the solution directory; exported values are relative to the project root so
# manifests and board.mk stay readable and portable.

solution_require_context() {
	[ -n "${SOLUTION_NAME:-}" ] && [ -n "${SOLUTION_DIR:-}" ] || {
		echo "config_model: solution helper called outside load_solution" >&2
		return 1
	}
}

solution_project_relpath() {
	local rel=$1
	printf 'solutions/%s/%s' "$SOLUTION_NAME" "$rel"
}

solution_add_kernel_fragment() {
	local rel=$1 path project_rel
	solution_require_context || return 1
	path="$SOLUTION_DIR/$rel"
	[ -f "$path" ] || {
		echo "config_model: solution $SOLUTION_NAME kernel fragment not found: $path" >&2
		return 1
	}
	project_rel=$(solution_project_relpath "$rel")
	append_var RK_KERNEL_DEFCONFIG_FRAGMENT "$project_rel"
}

solution_add_kernel_patch_dir() {
	local rel=$1 path project_rel
	solution_require_context || return 1
	path="$SOLUTION_DIR/$rel"
	[ -d "$path" ] || {
		echo "config_model: solution $SOLUTION_NAME kernel patch dir not found: $path" >&2
		return 1
	}
	project_rel=$(solution_project_relpath "$rel")
	append_var RK_SOLUTION_KERNEL_PATCH_DIRS "$project_rel"
}

solution_add_kernel_source_overlay() {
	local rel=$1 path project_rel
	solution_require_context || return 1
	path="$SOLUTION_DIR/$rel"
	[ -d "$path" ] || {
		echo "config_model: solution $SOLUTION_NAME kernel source overlay not found: $path" >&2
		return 1
	}
	project_rel=$(solution_project_relpath "$rel")
	append_var RK_SOLUTION_KERNEL_SOURCE_OVERLAYS "$project_rel"
}

solution_add_dts_fragment() {
	local rel=$1 path project_rel
	solution_require_context || return 1
	path="$SOLUTION_DIR/$rel"
	[ -f "$path" ] || {
		echo "config_model: solution $SOLUTION_NAME DTS fragment not found: $path" >&2
		return 1
	}
	project_rel=$(solution_project_relpath "$rel")
	append_var RK_SOLUTION_DTS_FRAGMENTS "$project_rel"
}

solution_add_buildroot_fragment() {
	local rel=$1 path project_rel
	solution_require_context || return 1
	path="$SOLUTION_DIR/$rel"
	[ -f "$path" ] || {
		echo "config_model: solution $SOLUTION_NAME Buildroot fragment not found: $path" >&2
		return 1
	}
	project_rel=$(solution_project_relpath "$rel")
	append_var RK_SOLUTION_BUILDROOT_FRAGMENTS "$project_rel"
}

solution_add_rootfs_overlay() {
	local rel=$1 path project_rel
	solution_require_context || return 1
	path="$SOLUTION_DIR/$rel"
	[ -d "$path" ] || {
		echo "config_model: solution $SOLUTION_NAME rootfs overlay not found: $path" >&2
		return 1
	}
	project_rel=$(solution_project_relpath "$rel")
	append_var RK_POST_OVERLAY "$project_rel"
}

solution_set_module_loader() {
	local rel=$1 path project_rel
	solution_require_context || return 1
	path="$SOLUTION_DIR/$rel"
	[ -f "$path" ] || {
		echo "config_model: solution $SOLUTION_NAME module loader not found: $path" >&2
		return 1
	}
	if [ -n "${RK_SOLUTION_MODULE_LOADER:-}" ]; then
		echo "config_model: multiple solutions define a module loader: $RK_SOLUTION_MODULE_LOADER and $rel" >&2
		return 1
	fi
	project_rel=$(solution_project_relpath "$rel")
	export RK_SOLUTION_MODULE_LOADER="$project_rel"
}

solution_set_partition_table() {
	local fs_order=$1
	shift
	solution_require_context || return 1
	[ "$#" -gt 0 ] || {
		echo "config_model: solution_set_partition_table requires entries" >&2
		return 1
	}
	PARTITION_FS_ORDER=$fs_order
	set_partition_table "$@"
}

# Declare a solution hook for a build/package phase. No suffix means a single
# script; the legacy RK_PRE_BUILD_*/RK_POST_BUILD_* variables remain the
# supported override surface for BoardConfigs and existing solutions.
solution_set_hook() {
	local phase=$1 rel=$2 path project_rel var
	solution_require_context || return 1
	case "$phase" in
	pre-oem) var=RK_PRE_BUILD_OEM_SCRIPT ;;
	post-build) var=RK_POST_BUILD_SCRIPT ;;
	pre-userdata) var=RK_PRE_BUILD_USERDATA_SCRIPT ;;
	*)
		echo "config_model: unknown hook phase '$phase'" >&2
		return 1
		;;
	esac
	path="$SOLUTION_DIR/$rel"
	[ -f "$path" ] || {
		echo "config_model: solution $SOLUTION_NAME $phase hook not found: $path" >&2
		return 1
	}
	project_rel=$(solution_project_relpath "$rel")
	export "$var=$project_rel"
}

solution_add_app() {
	local rel=$1 path value
	solution_require_context || return 1
	case "$rel" in
	/*)
		path=$rel
		value=$rel
		;;
	app/* | boards/* | rootfs/* | patches/* | solutions/*)
		path="$CONFIG_MODEL_DIR/$rel"
		value=$rel
		;;
	*)
		path="$SOLUTION_DIR/$rel"
		value=$(solution_project_relpath "$rel")
		;;
	esac
	[ -d "$path" ] || {
		echo "config_model: solution $SOLUTION_NAME app path not found: $path" >&2
		return 1
	}
	append_var RK_SOLUTION_APPS "$value"
}

load_solution() {
	local name=$1 solution_file
	[ -n "$name" ] || {
		echo "config_model: load_solution requires a solution name" >&2
		return 1
	}
	solution_file="$SOLUTIONS_DIR/$name/solution.mk"
	[ -f "$solution_file" ] || {
		echo "config_model: unknown solution '$name' (missing $solution_file)" >&2
		return 1
	}
	append_var RK_SOLUTION_NAMES "$name"
	SOLUTION_NAME="$name"
	SOLUTION_DIR="$SOLUTIONS_DIR/$name"
	source "$solution_file" || {
		SOLUTION_NAME=""
		SOLUTION_DIR=""
		return 1
	}
	SOLUTION_NAME=""
	SOLUTION_DIR=""
}

load_board_config_model() {
	local board=$1 storage=$2 rootfs_type=$3 product=$4
	shift 4
	local soc=${board%%/*}
	local feature
	local f

	f="$CONFIG_MODEL_DIR/boards/$soc/common/common.mk"
	[ -f "$f" ] || { echo "config_model: missing $f" >&2; return 1; }
	source "$f"

	f="$CONFIG_MODEL_DIR/boards/$board/board.mk"
	[ -f "$f" ] || { echo "config_model: missing $f" >&2; return 1; }
	source "$f"

	load_storage_profile "$storage" || return 1
	load_rootfs_profile "$rootfs_type" || return 1
	load_product_profile "$product" || return 1

	for feature in "$@"; do
		load_profile_feature "$feature" || return 1
	done

	load_buildroot_tool_fragments || return 1
}

# Define partitions once as "name:size[@offset]:fs[:mount]" entries and
# materialize the legacy bootargs/partition-variable forms consumed by current
# packaging scripts. fs=raw/fit entries are omitted from filesystem config.
set_partition_table() {
	local entry name spec fs mount item
	local cmd="" fs_table="" fs_cfg=""
	local names=() specs=() fss=() mounts=()

	for entry in "$@"; do
		IFS=: read -r name spec fs mount <<<"$entry"
		[ -n "$name" ] && [ -n "$spec" ] || {
			echo "set_partition_table: invalid entry '$entry'" >&2
			return 1
		}
		fs=${fs:-raw}
		mount=${mount:-IGNORE}
		names+=("$name")
		specs+=("$spec")
		fss+=("$fs")
		mounts+=("$mount")
		cmd="${cmd:+$cmd,}$spec($name)"
	done

	if [ -n "${PARTITION_FS_ORDER:-}" ]; then
		local order=($PARTITION_FS_ORDER)
		for name in "${order[@]}"; do
			for i in "${!names[@]}"; do
				if [ "${names[$i]}" = "$name" ]; then
					fs=${fss[$i]}
					if [ "$fs" != "raw" ] && [ "$fs" != "fit" ]; then
						fs_cfg="${fs_cfg:+$fs_cfg,}${names[$i]}@${mounts[$i]}@$fs"
					fi
					break
				fi
			done
		done
	else
		for i in "${!names[@]}"; do
			fs=${fss[$i]}
			if [ "$fs" != "raw" ] && [ "$fs" != "fit" ]; then
				fs_cfg="${fs_cfg:+$fs_cfg,}${names[$i]}@${mounts[$i]}@$fs"
			fi
		done
	fi

	export RK_PARTITION_TABLE="$*"
	export RK_PARTITION_CMD_IN_ENV="$cmd"
	export RK_PARTITION_FS_TYPE_CFG="$fs_cfg"
}
