#!/bin/bash
# Fast developer rootfs (and OEM app/module) update over SSH + rsync.
# Syncs the finalized host rootfs staging onto the running board's writable
# UBIFS rootfs; updates /oem separately when present.
set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/board-common.sh"

DO_BUILD=0
DO_ROOT=1
DO_OEM=1
DO_DELETE=1
DO_REBOOT=0
DRY_RUN=0

usage() {
	cat <<'USAGE'
Usage: update-rootfs.sh [OPTIONS]

Fast file-level rootfs update to a running board over SSH/rsync.
The board rootfs is writable UBIFS (ubi0:rootfs); changes persist across reboot.
/oem (drivers, rkipc, media apps) is synced as well when mounted.

Options:
  --host <ip>          Board address (env BOARD_HOST, default 172.32.0.93)
  --user <name>        SSH user (env BOARD_USER, default root)
  --port <port>        SSH port (env BOARD_PORT, default 22)
  --password <pass>    SSH password (or env BOARD_PASSWORD; otherwise use keys/prompt)
  --build              Run ./build.sh firmware first to refresh final staging
  --rootfs-dir <dir>   Override finalized rootfs staging directory
  --oem-dir <dir>      Override finalized oem staging directory
  --root-only          Sync only rootfs (/), skip /oem
  --oem-only           Sync only /oem
  --no-delete          Do not delete files missing on host (default mirrors with delete)
  --dry-run, -n        Show what would be changed, do not modify board
  --reboot             Reboot board after sync
  -h, --help           Show this help

Notes:
  - Run ./build.sh firmware at least once (or pass --build) so the staging dir
    contains final S20linkmount/S21appinit/app/media root files.
  - Excludes volatile paths (/proc,/sys,/dev,/tmp,/run), mounted /oem and
    /userdata, /root/.ssh, host keys, runtime logs, and /etc/luckfox.cfg.
USAGE
}

while [ $# -gt 0 ]; do
	case "$1" in
	--host) BOARD_HOST=${2:?}; shift 2 ;;
	--user) BOARD_USER=${2:?}; shift 2 ;;
	--port) BOARD_PORT=${2:?}; shift 2 ;;
	--password) BOARD_PASSWORD=${2:?}; shift 2 ;;
	--build) DO_BUILD=1; shift ;;
	--rootfs-dir) ROOTFS_DIR=${2:?}; shift 2 ;;
	--oem-dir) OEM_DIR=${2:?}; shift 2 ;;
	--root-only) DO_OEM=0; shift ;;
	--oem-only) DO_ROOT=0; shift ;;
	--no-delete) DO_DELETE=0; shift ;;
	--dry-run | -n) DRY_RUN=1; shift ;;
	--reboot) DO_REBOOT=1; shift ;;
	-h | --help) usage; exit 0 ;;
	*) die "Unknown option: $1" ;;
	esac
done

require_cmd ssh
require_cmd rsync

if [ "$DO_BUILD" = 1 ]; then
	info "Building final rootfs/oem staging: ./build.sh firmware"
	(cd "$SDK_ROOT_DIR" && ./build.sh firmware)
fi

resolve_output_dirs

if [ "$DO_ROOT" = 1 ]; then
	[ -n "${ROOTFS_DIR:-}" ] && [ -d "$ROOTFS_DIR" ] ||
		die "Rootfs staging directory not found; run ./build.sh firmware first (or pass --build)"
	for marker in bin/sdkinfo etc/init.d/S20linkmount etc/init.d/S21appinit; do
		[ -f "$ROOTFS_DIR/$marker" ] || die "Incomplete rootfs staging (missing $marker): $ROOTFS_DIR; run ./build.sh firmware first"
	done
fi
if [ "$DO_OEM" = 1 ]; then
	[ -n "${OEM_DIR:-}" ] && [ -d "$OEM_DIR" ] || die "OEM staging directory not found: ${OEM_DIR:-}"
fi

setup_board_auth

info "Connecting to ${BOARD_USER}@${BOARD_HOST}:${BOARD_PORT} ..."
remote_state=$(board_ssh "set -e
	command -v rsync >/dev/null 2>&1 || { echo 'rsync not found on board' >&2; exit 1; }
	test -w / || { echo 'board rootfs is not writable' >&2; exit 1; }
	oem=0
	if [ -d /oem ] && mountpoint -q /oem 2>/dev/null; then oem=1; fi
	echo \"oem_mounted=\$oem\"
") || die "Board preflight failed"
info "Board preflight: $remote_state"

oem_mounted=0
case "$remote_state" in
*oem_mounted=1*) oem_mounted=1 ;;
esac
if [ "$DO_OEM" = 1 ] && [ "$oem_mounted" != 1 ]; then
	if [ "$DO_ROOT" != 1 ]; then
		die "/oem is not a mounted filesystem on the board"
	fi
	warn "/oem is not mounted on the board; skipping OEM sync"
	DO_OEM=0
fi

ssh_rsh=$(ssh_rsh_command)
rsync_opts=(-aH --no-times --checksum --numeric-ids --itemize-changes)
[ "$DRY_RUN" = 1 ] && rsync_opts+=(-n)
[ "$DO_DELETE" = 1 ] && rsync_opts+=(--delete)

if [ "$DO_ROOT" = 1 ]; then
	root_excludes=(
		--exclude=/dev
		--exclude=/proc
		--exclude=/sys
		--exclude=/tmp
		--exclude=/run
		--exclude=/oem
		--exclude=/userdata
		--exclude=/data
		--exclude=/root/.ssh
		--exclude=/usr/local
		--exclude=/var/run
		--exclude=/var/log
		--exclude=/var/lock
		--exclude=/var/tmp
		--exclude=/var/lib/misc
		--exclude=/var/lib/seedrng
		--exclude=/var/db/dhcpcd
		--exclude=/var/empty
		--exclude=/etc/random-seed
		--exclude=/etc/luckfox.cfg
		--exclude='/etc/ssh/ssh_host_*'
		--exclude=/etc/mtab
	)
	info "Syncing rootfs: $ROOTFS_DIR/ -> ${BOARD_USER}@${BOARD_HOST}:/"
	board_rsync "${rsync_opts[@]}" "${root_excludes[@]}" \
		-e "$ssh_rsh" \
		"$ROOTFS_DIR/" "${BOARD_USER}@${BOARD_HOST}:/"
fi

if [ "$DO_OEM" = 1 ]; then
	oem_excludes=(
		--exclude='/.*'
	)
	info "Syncing OEM: $OEM_DIR/ -> ${BOARD_USER}@${BOARD_HOST}:/oem/"
	board_rsync "${rsync_opts[@]}" "${oem_excludes[@]}" \
		-e "$ssh_rsh" \
		"$OEM_DIR/" "${BOARD_USER}@${BOARD_HOST}:/oem/"
fi

if [ "$DRY_RUN" = 1 ]; then
	info "Dry-run complete; nothing changed on board"
	exit 0
fi

board_ssh "sync" || warn "Remote sync failed (continuing)"
info "Rootfs/OEM sync complete"

if [ "$DO_REBOOT" = 1 ]; then
	info "Rebooting board ..."
	board_ssh "sync; reboot" >/dev/null 2>&1 || true
fi
