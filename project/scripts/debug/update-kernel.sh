#!/bin/bash
# Fast online kernel (FIT boot.img) update over SSH + MTD on a running board.
# Writes the raw boot partition (default: /dev/block/by-name/boot -> mtd3).
set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/board-common.sh"

DO_BUILD=0
DO_BACKUP=1
DO_VERIFY=1
DO_REBOOT=0
DRY_RUN=0
ASSUME_YES=0
IMAGE=""
BACKUP_DIR="${BACKUP_DIR:-$SDK_ROOT_DIR/output/debug-backups}"

usage() {
	cat <<'USAGE'
Usage: update-kernel.sh [OPTIONS] [boot.img]

Flash a FIT kernel image to the running board's raw boot MTD partition
(default /dev/block/by-name/boot on SPI NAND, mtd3).

Options:
  --host <ip>          Board address (env BOARD_HOST, default 172.32.0.93)
  --user <name>        SSH user (env BOARD_USER, default root)
  --port <port>        SSH port (env BOARD_PORT, default 22)
  --password <pass>    SSH password (or env BOARD_PASSWORD; otherwise use keys/prompt)
  --build              Run ./build.sh kernel before flashing
  --image <file>       Image to flash (default: output/image/boot.img)
  --no-backup          Do not download the current boot partition first
  --backup-dir <dir>   Backup directory (default: output/debug-backups)
  --no-verify          Skip readback checksum verification (not recommended)
  --reboot             Reboot the board after successful verification
  --dry-run            Run remote preflight checks only; do not upload/flash
  --yes                Do not ask for confirmation
  -h, --help           Show this help

Note: only the boot FIT image is flashed; kernel modules/apps in /oem
(e.g. st7565-dual.ko, rk_lcd_preview) require a rootfs/oem update.

Environment:
  BOARD_PASSWORD=luckfox ./project/scripts/debug/update-kernel.sh --build --yes --reboot
USAGE
}

while [ $# -gt 0 ]; do
	case "$1" in
	--host) BOARD_HOST=${2:?}; shift 2 ;;
	--user) BOARD_USER=${2:?}; shift 2 ;;
	--port) BOARD_PORT=${2:?}; shift 2 ;;
	--password) BOARD_PASSWORD=${2:?}; shift 2 ;;
	--build) DO_BUILD=1; shift ;;
	--image) IMAGE=${2:?}; shift 2 ;;
	--no-backup) DO_BACKUP=0; shift ;;
	--backup-dir) BACKUP_DIR=${2:?}; shift 2 ;;
	--no-verify) DO_VERIFY=0; shift ;;
	--reboot) DO_REBOOT=1; shift ;;
	--dry-run) DRY_RUN=1; shift ;;
	--yes) ASSUME_YES=1; shift ;;
	-h | --help) usage; exit 0 ;;
	-*) die "Unknown option: $1" ;;
	*) IMAGE=$1; shift ;;
	esac
done

require_cmd ssh
resolve_output_dirs
[ -n "${IMAGE}" ] || IMAGE="$IMAGE_DIR/boot.img"

if [ "$DO_BUILD" = 1 ]; then
	info "Building kernel: ./build.sh kernel"
	(cd "$SDK_ROOT_DIR" && ./build.sh kernel)
fi

[ -f "$IMAGE" ] || die "Kernel image not found: $IMAGE"
local_size=$(stat -c %s "$IMAGE")
[ "$local_size" -gt 0 ] || die "Kernel image is empty: $IMAGE"

setup_board_auth

info "Connecting to ${BOARD_USER}@${BOARD_HOST}:${BOARD_PORT} ..."
remote_info=$(board_ssh 'set -e
	dev=$(readlink -f /dev/block/by-name/boot 2>/dev/null || echo /dev/mtd3)
	[ -c "$dev" ] || { echo "boot MTD device not found: $dev" >&2; exit 1; }
	mtd=${dev##*/}
	name=$(cat /sys/class/mtd/$mtd/name 2>/dev/null || true)
	[ "$name" = boot ] || { echo "unexpected MTD name: $mtd=$name" >&2; exit 1; }
	size=$(cat /sys/class/mtd/$mtd/size)
	ersize=$(cat /sys/class/mtd/$mtd/erasesize)
	if ! grep -q nand /proc/cmdline; then
		echo "warning: /proc/cmdline does not look like NAND" >&2
	fi
	for t in flash_erase nandwrite nanddump sha256sum; do
		command -v $t >/dev/null 2>&1 || { echo "missing board tool: $t" >&2; exit 1; }
	done
	printf "dev=%s\nsize=%s\nerasesize=%s\n" "$dev" "$size" "$ersize"
') || die "Board preflight failed"
info "Board boot partition:"
printf '%s\n' "$remote_info"

remote_dev=$(printf '%s\n' "$remote_info" | sed -n 's/^dev=//p')
remote_size=$(printf '%s\n' "$remote_info" | sed -n 's/^size=//p')
[ -n "$remote_dev" ] && [ -n "$remote_size" ] || die "Failed to parse board preflight output"
[ "$local_size" -le "$remote_size" ] || die "Image ($local_size bytes) is larger than boot partition ($remote_size bytes)"

info "Image: $IMAGE ($local_size bytes, sha256 $(sha256sum "$IMAGE" | awk '{print $1}'))"
if [ "$DRY_RUN" = 1 ]; then
	info "Dry-run complete; would flash $IMAGE to $remote_dev on ${BOARD_USER}@${BOARD_HOST}"
	exit 0
fi

if [ "$ASSUME_YES" != 1 ]; then
	printf 'Flash %s to %s on %s@%s? [y/N] ' "$IMAGE" "$remote_dev" "$BOARD_USER" "$BOARD_HOST"
	read -r answer
	case "$answer" in y | Y | yes | YES) ;; *) info "Aborted"; exit 1 ;; esac
fi

remote_tmp="/tmp/luckfox-boot-$$.img"
REBOOTING=0
cleanup_remote() {
	[ "$REBOOTING" = 1 ] && return 0
	board_ssh "rm -f '$remote_tmp' /tmp/luckfox-boot-$$.verify /tmp/luckfox-boot-$$.backup" >/dev/null 2>&1 || true
}
trap 'cleanup_remote; cleanup_board_askpass' EXIT

info "Uploading image to board $remote_tmp ..."
board_ssh "cat > '$remote_tmp'" <"$IMAGE"
remote_sha=$(board_ssh "sha256sum '$remote_tmp' | awk '{print \$1}'")
local_sha=$(sha256sum "$IMAGE" | awk '{print $1}')
[ "$remote_sha" = "$local_sha" ] || die "Uploaded image checksum mismatch (local=$local_sha remote=$remote_sha)"
info "Upload verified"

if [ "$DO_BACKUP" = 1 ]; then
	mkdir -p "$BACKUP_DIR"
	backup_file="$BACKUP_DIR/${BOARD_ID}-boot-$(date +%Y%m%d-%H%M%S).img"
	info "Backing up current boot partition to $backup_file ..."
	board_ssh "set -e
		nanddump -q -f /tmp/luckfox-boot-$$.backup '$remote_dev' >/dev/null 2>&1
		cat /tmp/luckfox-boot-$$.backup
		rm -f /tmp/luckfox-boot-$$.backup
	" >"$backup_file"
	[ "$(stat -c %s "$backup_file")" -eq "$remote_size" ] || {
		rm -f "$backup_file"
		die "Boot backup size mismatch; aborting before flash"
	}
	info "Backup saved: $backup_file"
fi

info "Erasing and writing $remote_dev ..."
board_ssh "set -e
	flash_erase -q '$remote_dev' 0 0
	sync
	nandwrite -q -p '$remote_dev' '$remote_tmp'
	sync
" || die "Flash failed"

if [ "$DO_VERIFY" = 1 ]; then
	info "Verifying readback ..."
	verify_cmd="set -e
		nanddump -q -f /tmp/luckfox-boot-$$.verify '$remote_dev' >/dev/null 2>&1
		head -c $local_size /tmp/luckfox-boot-$$.verify | sha256sum
		rm -f /tmp/luckfox-boot-$$.verify
	"
	readback_sha=$(board_ssh "$verify_cmd" | awk '{print $1}')
	[ "$readback_sha" = "$local_sha" ] || {
		die "Readback checksum mismatch: expected $local_sha got $readback_sha"
	}
	info "Readback verified (sha256=$local_sha)"
fi

info "Kernel update complete"
info "Note: /oem kernel modules and apps are NOT updated by this script"
if [ "$DO_REBOOT" = 1 ]; then
	board_ssh "rm -f '$remote_tmp' /tmp/luckfox-boot-$$.verify /tmp/luckfox-boot-$$.backup" >/dev/null 2>&1 || true
	REBOOTING=1
	info "Rebooting board ..."
	board_ssh "sync; reboot" >/dev/null 2>&1 || true
fi
