#!/bin/bash
# Compile a board-level DTS kept outside the vendor kernel/U-Boot trees.
#
# Usage:
#   build-dtb.sh kernel <kernel-dir> <obj-dir> <arch> <dts> <dtb>
#   build-dtb.sh uboot  <uboot-dir> <dts> <dtb>
set -euo pipefail

usage() {
	cat >&2 <<'EOF'
Usage:
  build-dtb.sh kernel <kernel-dir> <obj-dir> <arch> <dts> <dtb>
  build-dtb.sh uboot  <uboot-dir> <dts> <dtb>
EOF
	exit 1
}

[ "$#" -ge 1 ] || usage

mode=$1
shift
host_cc=${HOSTCC:-gcc}

case "$mode" in
kernel)
	[ "$#" -eq 5 ] || usage
	kernel_dir=$1
	obj_dir=$2
	arch=$3
	dts=$4
	dtb=$5

	[ -f "$dts" ] || { echo "build-dtb: DTS not found: $dts" >&2; exit 1; }
	dts_dir=$(cd "$(dirname "$dts")" && pwd)
	board_dir=$(dirname "$dts_dir")
	common_dts_dir=$(dirname "$board_dir")/common/dts
	board_include_dirs=(-I "$dts_dir")
	dtc_include_args=(-i "$dts_dir")
	dtc_flags=()
	if [ -d "$common_dts_dir" ]; then
		common_dts_dir=$(cd "$common_dts_dir" && pwd)
		board_include_dirs+=(-I "$common_dts_dir")
		dtc_include_args+=(-i "$common_dts_dir")
	fi
	vendor_dts_dir="$kernel_dir/arch/$arch/boot/dts"
	dtc_bin="$obj_dir/scripts/dtc/dtc"
	[ -x "$dtc_bin" ] || { echo "build-dtb: kernel dtc not found: $dtc_bin" >&2; exit 1; }
	# arm64 vendor DTS files live under .../boot/dts/rockchip.
	vendor_dts_subdirs=()
	vendor_dts_inc_args=(-I"$vendor_dts_dir")
	if [ -d "$vendor_dts_dir/rockchip" ]; then
		vendor_dts_subdirs+=("$vendor_dts_dir/rockchip")
		vendor_dts_inc_args+=(-I"$vendor_dts_dir/rockchip")
	fi

	dtc_include_args+=(
		-i "$vendor_dts_dir"
		-i "$kernel_dir/scripts/dtc/include-prefixes"
	)
	for d in "${vendor_dts_subdirs[@]}"; do
		dtc_include_args+=(-i "$d")
	done
	dtc_flags=(
		-Wno-interrupt_provider
		-Wnode_disabled
		-Wnode_empty
		-Wno-unit_address_vs_reg
		-Wno-unit_address_format
		-Wno-avoid_unnecessary_addr_size
		-Wno-alias_paths
		-Wno-graph_child_address
		-Wno-simple_bus_reg
		-Wno-unique_unit_address
		-Wno-pci_device_reg
	)
	if grep -q '^CONFIG_DTC_SYMBOLS=y' "$obj_dir/.config" 2>/dev/null; then
		dtc_flags+=(-@)
	fi

	dts_input=$dts
	preprocess() {
		local out=$1
		"$host_cc" -E -nostdinc \
			"${board_include_dirs[@]}" \
			"${vendor_dts_inc_args[@]}" \
			-I"$kernel_dir/scripts/dtc/include-prefixes" \
			-undef -D__DTS__ -x assembler-with-cpp \
			-o "$out" "$dts_input"
	}
	;;
uboot)
	[ "$#" -eq 3 ] || usage
	uboot_dir=$1
	dts=$2
	dtb=$3
	dts_input=$dts

	[ -f "$dts" ] || { echo "build-dtb: DTS not found: $dts" >&2; exit 1; }
	dts_dir=$(cd "$(dirname "$dts")" && pwd)
	vendor_dts_dir="$uboot_dir/arch/arm/dts"
	dtc_bin="$uboot_dir/scripts/dtc/dtc"
	[ -x "$dtc_bin" ] || { echo "build-dtb: U-Boot dtc not found: $dtc_bin" >&2; exit 1; }

	dtc_include_args=(
		-i "$dts_dir"
		-i "$vendor_dts_dir"
	)
	dtc_flags=()

	preprocess() {
		local out=$1
		"$host_cc" -E -nostdinc \
			-I"$dts_dir" \
			-I"$vendor_dts_dir" \
			-I"$vendor_dts_dir/include" \
			-I"$uboot_dir/include" \
			-I"$uboot_dir/arch/arm/include" \
			-include "$uboot_dir/include/linux/kconfig.h" \
			-D__ASSEMBLY__ -undef -D__DTS__ \
			-x assembler-with-cpp \
			-o "$out" "$dts_input"
	}
	;;
*)
	usage
	;;
esac

tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/build-dtb.XXXXXX")
trap 'rm -rf "$tmp_dir"' EXIT

if [ "$mode" = "kernel" ] && [ -n "${RK_SOLUTION_DTS_FRAGMENTS:-}" ]; then
	combined_dts="$tmp_dir/combined-solution.dts"
	printf '#include "%s"\n' "$dts_dir/$(basename "$dts")" >"$combined_dts"
	for frag in $RK_SOLUTION_DTS_FRAGMENTS; do
		[ -f "$frag" ] || { echo "build-dtb: solution DTS fragment not found: $frag" >&2; exit 1; }
		frag_dir=$(cd "$(dirname "$frag")" && pwd)
		board_include_dirs+=(-I "$frag_dir")
		dtc_include_args+=(-i "$frag_dir")
		printf '#include "%s"\n' "$frag" >>"$combined_dts"
	done
	dts_input=$combined_dts
fi

mkdir -p "$(dirname "$dtb")"
pre="$tmp_dir/preprocessed.dts"
preprocess "$pre"
"$dtc_bin" "${dtc_flags[@]}" -O dtb -o "$dtb" -b 0 \
	"${dtc_include_args[@]}" "$pre"
