#!/bin/bash
# Build/deploy/run one user-space app on the board without rebuilding firmware.
#
# This is intentionally a small SBC-style helper:
#   compile one app -> rsync it to /oem/usr -> run its RkLunch.sh manually.
# No application is registered as a boot daemon.
set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/board-common.sh"

usage() {
	cat <<'USAGE'
Usage: app.sh <app> [action ...] [options]

Apps:
  uvc_tiny / uvc_app_tiny   RK_APP_TYPE=UVC_TINY
  rkipc                     RK_APP_TYPE=RKIPC_RV1106 (or RV1103 on rv1103 board)
  wifi / wifi_app           RK_APP_TYPE=RK_WIFI_APP
  <other project/app dir>   set RK_APP_TYPE=<value> explicitly

Actions (default: build):
  build    Build only into output/out/apps/<app>
  deploy   rsync the built app into /oem/usr on the board
  run      Start /oem/usr/bin/RkLunch.sh on the board (logs to /tmp/app.log)
  stop     Run /oem/usr/bin/RkLunch-stop.sh on the board
  status   Show app processes and /tmp/app.log
  all      build + deploy + run

Options:
  --host <ip>        Board address (env BOARD_HOST, default 172.32.0.93)
  --user <name>      SSH user (env BOARD_USER, default root)
  --port <port>      SSH port (env BOARD_PORT, default 22)
  --password <pass>  SSH password (or env BOARD_PASSWORD)
  --no-run           With action "all": build + deploy only
  -h, --help         Show this help

Examples:
  export BOARD_PASSWORD=luckfox
  ./project/scripts/debug/app.sh uvc_tiny build
  ./project/scripts/debug/app.sh uvc_tiny deploy
  ./project/scripts/debug/app.sh uvc_tiny run
  ./project/scripts/debug/app.sh uvc_tiny all
USAGE
}

resolve_app() {
	local name="$1" chip=""
	case "$name" in
	uvc_tiny | uvc_app_tiny)
		APP_PKG="uvc_app_tiny"
		APP_RK_APP_TYPE=${RK_APP_TYPE:-UVC_TINY}
		;;
	rkipc)
		APP_PKG="rkipc"
		chip=$(sed -n 's/^RK_CHIP ?= //p' "$BOARD_MK" 2>/dev/null | head -n1)
		if [ -z "${RK_APP_TYPE:-}" ]; then
			if [ "$chip" = "rv1103" ]; then
				APP_RK_APP_TYPE="RKIPC_RV1103"
			else
				APP_RK_APP_TYPE="RKIPC_RV1106"
			fi
		else
			APP_RK_APP_TYPE=$RK_APP_TYPE
		fi
		;;
	wifi | wifi_app)
		APP_PKG="wifi_app"
		APP_RK_APP_TYPE=${RK_APP_TYPE:-RK_WIFI_APP}
		;;
	*)
		APP_PKG="$name"
		if [ ! -f "$SDK_ROOT_DIR/project/app/$APP_PKG/Makefile" ]; then
			die "Unknown app '$name' (no project/app/$name/Makefile)"
		fi
		[ -n "${RK_APP_TYPE:-}" ] || die "Set RK_APP_TYPE=<make token> for custom app '$name'"
		APP_RK_APP_TYPE=$RK_APP_TYPE
		;;
	esac
	[ -f "$SDK_ROOT_DIR/project/app/$APP_PKG/Makefile" ] ||
		die "App package not found: project/app/$APP_PKG"
	APP_NAME="$APP_PKG"
	APP_OUT="$SDK_ROOT_DIR/output/out/apps/$APP_NAME"
}

ensure_board_mk() {
	BOARD_MK=${BOARD_MK:-$SDK_ROOT_DIR/output/config/board.mk}
	if [ ! -f "$BOARD_MK" ]; then
		info "Generating output/config/board.mk ..."
		(cd "$SDK_ROOT_DIR" && ./build.sh config)
	fi
}

do_build() {
	ensure_board_mk
	info "Building $APP_PKG (RK_APP_TYPE=$APP_RK_APP_TYPE) -> $APP_OUT"
	rm -rf "$APP_OUT"
	make -C "$SDK_ROOT_DIR/project/app/$APP_PKG" \
		RK_APP_TYPE="$APP_RK_APP_TYPE" \
		RK_APP_OUTPUT="$APP_OUT"
	info "Built files:"
	find "$APP_OUT" -maxdepth 2 -type f -printf '  %P\n' 2>/dev/null | sort | head -n 40
}

do_deploy() {
	[ -d "$APP_OUT" ] || die "App output not found: $APP_OUT (run: $0 $APP_NAME build)"
	setup_board_auth
	require_cmd rsync
	info "Deploying $APP_NAME -> ${BOARD_USER}@${BOARD_HOST}:/oem/usr"
	board_ssh "mkdir -p /oem/usr/bin /oem/usr/lib /oem/usr/share /oem/usr/etc" ||
		die "Failed to connect to board ${BOARD_USER}@${BOARD_HOST}"

	local ssh_rsh target
	ssh_rsh=$(ssh_rsh_command)
	target="${BOARD_USER}@${BOARD_HOST}"
	local opts=(-aH --no-times --checksum --numeric-ids --itemize-changes)

	local sub
	for sub in bin lib share; do
		if [ -d "$APP_OUT/$sub" ]; then
			board_rsync "${opts[@]}" -e "$ssh_rsh" \
				"$APP_OUT/$sub/" "$target:/oem/usr/$sub/"
		fi
	done
	if [ -d "$APP_OUT/usr" ]; then
		board_rsync "${opts[@]}" -e "$ssh_rsh" \
			"$APP_OUT/usr/" "$target:/oem/usr/"
	fi
	if [ -d "$APP_OUT/etc" ]; then
		board_rsync "${opts[@]}" -e "$ssh_rsh" \
			"$APP_OUT/etc/" "$target:/oem/usr/etc/"
	fi
	if [ -d "$APP_OUT/root" ]; then
		board_rsync "${opts[@]}" -e "$ssh_rsh" \
			"$APP_OUT/root/" "$target:/"
	fi
	board_ssh "sync" || warn "Remote sync failed"
	info "Deploy complete"
}

do_run() {
	setup_board_auth
	info "Starting app on board (manual, no boot autostart) ..."
	board_ssh "if [ ! -f /oem/usr/bin/RkLunch.sh ]; then
		echo 'Missing /oem/usr/bin/RkLunch.sh; run deploy first' >&2
		exit 1
	fi
	if pidof rk_mpi_uvc >/dev/null 2>&1; then
		echo 'App already running; run stop first to avoid duplicate RKMPI resources' >&2
		exit 1
	fi
	sync
	nohup sh /oem/usr/bin/RkLunch.sh >/tmp/app.log 2>&1 </dev/null &
	echo started
	sleep 1
	ps | grep -E 'rk_mpi_uvc|rkipc|RkLunch' | grep -v grep || true"
	info "See logs with: $0 $APP_NAME status"
}

do_stop() {
	setup_board_auth
	info "Stopping app on board ..."
	board_ssh "if [ -f /oem/usr/bin/RkLunch-stop.sh ]; then
		sh /oem/usr/bin/RkLunch-stop.sh
	else
		killall rk_mpi_uvc 2>/dev/null || true
		killall rkipc 2>/dev/null || true
		killall RkLunch.sh 2>/dev/null || true
	fi"
}

do_status() {
	setup_board_auth
	board_ssh "echo '--- processes ---'
ps | grep -E 'rk_mpi_uvc|rkipc|RkLunch' | grep -v grep || true
echo '--- /tmp/app.log ---'
tail -n 30 /tmp/app.log 2>/dev/null || true"
}

APP_ARG=""
ACTIONS=()
DO_ALL_RUN=1

while [ $# -gt 0 ]; do
	case "$1" in
	--host) BOARD_HOST=${2:?}; shift 2 ;;
	--user) BOARD_USER=${2:?}; shift 2 ;;
	--port) BOARD_PORT=${2:?}; shift 2 ;;
	--password) BOARD_PASSWORD=${2:?}; shift 2 ;;
	--no-run) DO_ALL_RUN=0; shift ;;
	-h | --help) usage; exit 0 ;;
	build | deploy | run | stop | status | all) ACTIONS+=("$1"); shift ;;
	-*) die "Unknown option: $1" ;;
	*)
		if [ -z "$APP_ARG" ]; then
			APP_ARG=$1
			shift
		else
			die "Unexpected argument: $1"
		fi
		;;
	esac
done

[ -n "$APP_ARG" ] || { usage; exit 1; }
if [ "${#ACTIONS[@]}" -eq 0 ]; then
	ACTIONS=(build)
fi

export BOARD_HOST BOARD_USER BOARD_PORT
[ -n "${BOARD_PASSWORD:-}" ] && export BOARD_PASSWORD
BOARD_MK=${BOARD_MK:-$SDK_ROOT_DIR/output/config/board.mk}

resolve_app "$APP_ARG"

for action in "${ACTIONS[@]}"; do
	case "$action" in
	build) do_build ;;
	deploy) do_deploy ;;
	run) do_run ;;
	stop) do_stop ;;
	status) do_status ;;
	all)
		do_build
		do_deploy
		if [ "$DO_ALL_RUN" = 1 ]; then
			do_run
		fi
		;;
	esac
done
