#!/bin/bash
# Reboot a running board into Rockchip Loader/Maskrom USB download mode over SSH.
set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/board-common.sh"

MODE=loader
WAIT_FOR_USB=0

usage() {
	cat <<'USAGE'
Usage: enter-loader.sh [OPTIONS]

Reboot a running board into Rockchip USB download mode without pressing BOOT.
Uses board /usr/bin/rk-reboot (RESTART2 syscall) if available, otherwise
python3 syscall or devmem magic fallback.

Options:
  --host <ip>          Board address (env BOARD_HOST, default 172.32.0.93)
  --user <name>        SSH user (env BOARD_USER, default root)
  --port <port>        SSH port (env BOARD_PORT, default 22)
  --password <pass>    SSH password (or env BOARD_PASSWORD)
  --mode <mode>        loader (default), recovery, fastboot, normal, ... (Linux reboot-mode name)
  --wait               Wait until upgrade_tool sees the USB download device
  -h, --help           Show this help

After entering loader mode, flash with:
  ./rkflash.sh update
  ./rkflash.sh rootfs
or reset back to normal boot without flashing via:
  tools/linux/Linux_Upgrade_Tool/upgrade_tool db output/image/download.bin
  tools/linux/Linux_Upgrade_Tool/upgrade_tool rd
USAGE
}

while [ $# -gt 0 ]; do
	case "$1" in
	--host) BOARD_HOST=${2:?}; shift 2 ;;
	--user) BOARD_USER=${2:?}; shift 2 ;;
	--port) BOARD_PORT=${2:?}; shift 2 ;;
	--password) BOARD_PASSWORD=${2:?}; shift 2 ;;
	--mode) MODE=${2:?}; shift 2 ;;
	--wait) WAIT_FOR_USB=1; shift ;;
	-h | --help) usage; exit 0 ;;
	*) die "Unknown option: $1" ;;
	esac
done

case "$MODE" in
loader | bootloader) fallback_magic=0x5242C301 ;;
recovery) fallback_magic=0x5242C303 ;;
fastboot) fallback_magic=0x5242C309 ;;
normal) fallback_magic=0x5242C300 ;;
*) fallback_magic="" ;;
esac

require_cmd ssh
setup_board_auth

info "Connecting to ${BOARD_USER}@${BOARD_HOST}:${BOARD_PORT} ..."
board_ssh "set -e
command -v sync >/dev/null 2>&1
command -v rk-reboot >/dev/null 2>&1 || command -v python3 >/dev/null 2>&1 || command -v devmem >/dev/null 2>&1 || {
	echo 'No rk-reboot/python3/devmem found on board' >&2
	exit 1
}
" || die "Board preflight failed"

info "Requesting reboot mode '$MODE' ..."
# Run reboot in background so SSH can return before USB/network disappears.
remote_cmd=$(cat <<REMOTE
set -e
sync
if command -v rk-reboot >/dev/null 2>&1; then
	(rk-reboot '$MODE' >/dev/null 2>&1 &)
elif command -v python3 >/dev/null 2>&1; then
	(python3 -c "import ctypes; ctypes.CDLL(None).syscall(88, 0xfee1dead, 0x28121969, 0xa1b2c3d4, b'$MODE')" >/dev/null 2>&1 &)
elif [ -n "$fallback_magic" ] && command -v devmem >/dev/null 2>&1; then
	(busybox devmem 0xFF020200 32 $fallback_magic && sync && reboot -f) >/dev/null 2>&1 &
else
	echo "No supported software reboot method for mode '$MODE'" >&2
	exit 1
fi
REMOTE
)
board_ssh "$remote_cmd" || true

if [ "$WAIT_FOR_USB" = 1 ]; then
	upgrade_tool="$SDK_ROOT_DIR/tools/linux/Linux_Upgrade_Tool/upgrade_tool"
	info "Waiting for Rockchip USB download device ..."
	found=0
	for i in $(seq 1 20); do
		sleep 1
		out=$("$upgrade_tool" ld 2>&1 || true)
		if printf '%s\n' "$out" | grep -q 'DevNo='; then
			printf '%s\n' "$out"
			found=1
			break
		fi
	done
	[ "$found" = 1 ] || die "Timed out waiting for Rockchip USB download device"
fi

info "Reboot request sent to $MODE mode"
