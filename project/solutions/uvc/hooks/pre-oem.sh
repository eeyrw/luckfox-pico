#!/bin/bash
# UVC solution pre-OEM hook:
#   1. run the standard OEM trimming hook;
#   2. cross-build rk_mpi_uvc and install it into /oem/usr so the UVC
#      solution firmware is self-contained and can auto-start at boot.
set -euo pipefail

"$HOOK_PROJECT_DIR/rootfs/scripts/luckfox-buildroot-oem-pre.sh"

app_src="$HOOK_PROJECT_DIR/solutions/uvc/app"
app_out="${HOOK_OUTPUT_DIR:?}/apps/uvc_app_tiny"

# Hook execution uses env -i; provide minimal HOME/TMPDIR for cmake/make.
export HOME="${HOME:-/tmp}"
export TMPDIR="${TMPDIR:-/tmp}"

make -C "$app_src" \
	RK_APP_TYPE=UVC_TINY \
	RK_APP_OUTPUT="$app_out"

mkdir -p "$HOOK_STAGE_OEM/usr/bin" "$HOOK_STAGE_OEM/usr/share"
cp -a "$app_out/bin/." "$HOOK_STAGE_OEM/usr/bin/"
cp -a "$app_out/share/." "$HOOK_STAGE_OEM/usr/share/"
