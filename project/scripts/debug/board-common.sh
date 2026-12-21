#!/bin/bash
# Shared helpers for host-side debug update scripts.
# Sourced by update-kernel.sh / update-rootfs.sh.

DEBUG_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SDK_ROOT_DIR=$(cd "${DEBUG_DIR}/../../.." && pwd)

BOARD_HOST=${BOARD_HOST:-172.32.0.93}
BOARD_USER=${BOARD_USER:-root}
BOARD_PORT=${BOARD_PORT:-22}
BOARD_ASKPASS_FILE=""

info() { printf '[debug] %s\n' "$*"; }
warn() { printf '[debug:warn] %s\n' "$*" >&2; }
die() { printf '[debug:error] %s\n' "$*" >&2; exit 1; }

require_cmd() {
	command -v "$1" >/dev/null 2>&1 || die "Host command not found: $1"
}

cleanup_board_askpass() {
	if [ -n "${BOARD_ASKPASS_FILE:-}" ] && [ -f "$BOARD_ASKPASS_FILE" ]; then
		rm -f "$BOARD_ASKPASS_FILE"
	fi
}

setup_board_auth() {
	if [ -n "${BOARD_PASSWORD:-}" ]; then
		export BOARD_PASSWORD
		BOARD_ASKPASS_FILE=$(mktemp "${TMPDIR:-/tmp}/luckfox-askpass.XXXXXX") ||
			die "Failed to create askpass helper"
		cat >"$BOARD_ASKPASS_FILE" <<'ASKPASS'
#!/bin/sh
printf '%s\n' "$BOARD_PASSWORD"
ASKPASS
		chmod 700 "$BOARD_ASKPASS_FILE"
		export SSH_ASKPASS="$BOARD_ASKPASS_FILE"
		export SSH_ASKPASS_REQUIRE=force
		export DISPLAY="${DISPLAY:-:0}"
	fi
	trap cleanup_board_askpass EXIT
}

# Print the ssh command options (safe for eval / rsync -e).
ssh_rsh_command() {
	local auth_opts=""
	if [ -n "${BOARD_PASSWORD:-}" ]; then
		auth_opts="-o PubkeyAuthentication=no -o PreferredAuthentications=password"
	fi
	printf 'ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 -o LogLevel=ERROR %s -p %s' "$auth_opts" "$BOARD_PORT"
}

board_ssh() {
	local ssh_opts=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
		-o ConnectTimeout=10 -o LogLevel=ERROR -p "$BOARD_PORT")
	if [ -n "${BOARD_PASSWORD:-}" ]; then
		ssh_opts+=(-o PubkeyAuthentication=no -o PreferredAuthentications=password -o NumberOfPasswordPrompts=1)
	fi
	if [ -n "${SSH_ASKPASS:-}" ] && command -v setsid >/dev/null 2>&1; then
		setsid -w ssh "${ssh_opts[@]}" "${BOARD_USER}@${BOARD_HOST}" "$@"
	else
		ssh "${ssh_opts[@]}" "${BOARD_USER}@${BOARD_HOST}" "$@"
	fi
}

board_rsync() {
	if [ -n "${SSH_ASKPASS:-}" ] && command -v setsid >/dev/null 2>&1; then
		setsid -w rsync "$@"
	else
		rsync "$@"
	fi
}

resolve_output_dirs() {
	IMAGE_DIR=${IMAGE_DIR:-$SDK_ROOT_DIR/output/image}
	OUT_DIR=${OUT_DIR:-$SDK_ROOT_DIR/output/out}
	BOARD_MK=${BOARD_MK:-$SDK_ROOT_DIR/output/config/board.mk}

	if [ -z "${ROOTFS_DIR:-}" ]; then
		local d matches=()
		for d in "$OUT_DIR"/rootfs_*; do
			[ -d "$d" ] && matches+=("$d")
		done
		if [ "${#matches[@]}" -eq 1 ]; then
			ROOTFS_DIR=${matches[0]}
		elif [ "${#matches[@]}" -gt 1 ]; then
			die "Multiple rootfs staging dirs under $OUT_DIR; set ROOTFS_DIR explicitly"
		fi
	fi
	OEM_DIR=${OEM_DIR:-$OUT_DIR/oem}

	local current_board=""
	if [ -L "$SDK_ROOT_DIR/output/current" ] || [ -d "$SDK_ROOT_DIR/output/current" ]; then
		current_board=$(readlink -f "$SDK_ROOT_DIR/output/current" 2>/dev/null || true)
	fi
	BOARD_ID=${BOARD_ID:-${current_board##*/}}
	[ -n "$BOARD_ID" ] && [ "$BOARD_ID" != "/" ] || BOARD_ID=current
}
