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
