#!/bin/bash
# Layered board configuration loader shared by project/targets/*.mk and
# legacy BoardConfig wrappers.
#
# Load order (later layers override earlier ones):
#   SoC common -> board -> storage -> rootfs -> product -> features
# Target files may apply a small number of explicit overrides after this call.

CONFIG_MODEL_DIR=$(cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../.." && pwd)

append_var() {
	local name=$1 value=$2 current
	current=${!name:-}
	if [ -n "$current" ]; then
		export "$name=$current $value"
	else
		export "$name=$value"
	fi
}

load_board_config_model() {
	local board=$1 storage=$2 rootfs_type=$3 product=$4
	shift 4
	local soc=${board%%/*}
	local feature

	local f="$CONFIG_MODEL_DIR/boards/$soc/common/common.mk"
	[ -f "$f" ] || { echo "config_model: missing $f" >&2; return 1; }
	source "$f"

	f="$CONFIG_MODEL_DIR/boards/$board/board.mk"
	[ -f "$f" ] || { echo "config_model: missing $f" >&2; return 1; }
	source "$f"

	for f in \
		"$CONFIG_MODEL_DIR/profiles/storage/$storage.mk" \
		"$CONFIG_MODEL_DIR/profiles/rootfs/$rootfs_type.mk" \
		"$CONFIG_MODEL_DIR/profiles/product/$product.mk"; do
		[ -f "$f" ] || { echo "config_model: missing $f" >&2; return 1; }
		source "$f"
	done

	for feature in "$@"; do
		f="$CONFIG_MODEL_DIR/profiles/features/$feature.mk"
		[ -f "$f" ] || { echo "config_model: missing feature $feature ($f)" >&2; return 1; }
		source "$f"
	done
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
