#!/bin/bash
# UVC solution pre-OEM hook:
#   1. run the standard OEM trimming hook;
#   2. cross-build rk_mpi_uvc and install it into /oem/usr so the UVC
#      solution firmware is self-contained and can auto-start at boot.
set -euo pipefail

"$HOOK_PROJECT_DIR/rootfs/scripts/luckfox-buildroot-oem-pre.sh"

app_src="$HOOK_PROJECT_DIR/solutions/uvc/app"
app_out="${HOOK_OUTPUT_DIR:?}/apps/uvc_app_tiny"

# Hook execution uses env -i; restore the invoking user's HOME so Go module
# cache (and make/cmake temp) behave like a normal shell build.
if [ -z "${HOME:-}" ] || [ ! -d "${HOME:-}" ]; then
	HOME=$(getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6 || true)
	[ -n "$HOME" ] && [ -d "$HOME" ] || HOME=/tmp
	export HOME
fi
export TMPDIR="${TMPDIR:-/tmp}"

make -C "$app_src" \
	RK_APP_TYPE=UVC_TINY \
	RK_APP_OUTPUT="$app_out"

mkdir -p "$HOOK_STAGE_OEM/usr/bin" "$HOOK_STAGE_OEM/usr/share"
cp -a "$app_out/bin/." "$HOOK_STAGE_OEM/usr/bin/"
cp -a "$app_out/share/." "$HOOK_STAGE_OEM/usr/share/"

# WebRTC frontend for the UVC solution: built as a static ARMv7 Go binary and
# installed into the rootfs stage (/usr/bin is too large for the small /oem).
web_src="$HOOK_PROJECT_DIR/solutions/uvc/app/rk_webrtc"
web_out="${HOOK_OUTPUT_DIR:?}/apps/rk_webrtc"
GO_BIN=${GO:-${RK_WEBRTC_GO:-go}}
if ! command -v "$GO_BIN" >/dev/null 2>&1; then
	echo "UVC pre-oem: Go >= 1.24 is required to build rk_webrtc (set GO or PATH)" >&2
	exit 1
fi
rm -f "$web_out/bin/rk_webrtc"
make -C "$web_src" GO="$GO_BIN" PKG_BIN="$web_out"
mkdir -p "$HOOK_STAGE_ROOTFS/usr/bin"
install -m 0755 "$web_out/bin/rk_webrtc" "$HOOK_STAGE_ROOTFS/usr/bin/rk_webrtc"
