#!/bin/bash
# Build/deploy/run one user-space app on the board without rebuilding firmware.
#
# This is intentionally a small SBC-style helper for iterative development:
#   compile one app -> rsync it to /oem/usr -> start/stop it manually.
# The shipped UVC solution firmware already packages rk_mpi_uvc and starts it
# via /etc/init.d/S99uvc at boot; other apps remain manual / independent.
set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/board-common.sh"

usage() {
	cat <<'USAGE'
Usage: app.sh <app> [action ...] [options]

Apps:
  uvc_tiny / uvc_app_tiny   RK_APP_TYPE=UVC_TINY (project/solutions/uvc/app)
  fluidsynth_rt             RK_APP_TYPE=FLUIDSYNTH_RT (project/solutions/audio_rt/app)
  rk_webrtc                 Go WebRTC frontend in UVC solution
                            (project/solutions/uvc/app/rk_webrtc, rootfs /usr/bin)
  <other project/app dir>   set RK_APP_TYPE=<value> explicitly
                            (legacy apps archived under project/app/archive/)

Actions (default: build):
  build    Build only into output/out/apps/<app>
  deploy   rsync the built app into /oem/usr on the board
  run      Start the app directly on the board (uvc_tiny logs to /tmp/app.log)
  stop     Stop the app on the board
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
  GO=/path/to/go ./project/scripts/debug/app.sh rk_webrtc all
  ./project/scripts/debug/app.sh rk_webrtc status
USAGE
}

resolve_app() {
	local name="$1" chip=""
	APP_DIR=""
	case "$name" in
	uvc_tiny | uvc_app_tiny)
		APP_PKG="uvc_app_tiny"
		APP_DIR="$SDK_ROOT_DIR/project/solutions/uvc/app"
		APP_RK_APP_TYPE=${RK_APP_TYPE:-UVC_TINY}
		;;
	fluidsynth_rt)
		APP_PKG="fluidsynth_rt"
		APP_DIR="$SDK_ROOT_DIR/project/solutions/audio_rt/app"
		APP_RK_APP_TYPE=${RK_APP_TYPE:-FLUIDSYNTH_RT}
		;;
	rk_webrtc)
		APP_PKG="rk_webrtc"
		APP_DIR="$SDK_ROOT_DIR/project/solutions/uvc/app/rk_webrtc"
		APP_RK_APP_TYPE=${RK_APP_TYPE:-RK_WEBRTC}
		;;
	*)
		APP_PKG="$name"
		APP_DIR="$SDK_ROOT_DIR/project/app/$APP_PKG"
		if [ ! -f "$APP_DIR/Makefile" ]; then
			die "Unknown app '$name' (no project/app/$name/Makefile or solution app mapping; legacy apps are archived under project/app/archive/)"
		fi
		[ -n "${RK_APP_TYPE:-}" ] || die "Set RK_APP_TYPE=<make token> for custom app '$name'"
		APP_RK_APP_TYPE=$RK_APP_TYPE
		;;
	esac
	[ -f "$APP_DIR/Makefile" ] ||
		die "App package not found: $APP_DIR"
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
	make -C "$APP_DIR" \
		RK_APP_TYPE="$APP_RK_APP_TYPE" \
		RK_APP_OUTPUT="$APP_OUT"
	info "Built files:"
	find "$APP_OUT" -maxdepth 2 -type f -printf '  %P\n' 2>/dev/null | sort | head -n 40
}

do_deploy() {
	[ -d "$APP_OUT" ] || die "App output not found: $APP_OUT (run: $0 $APP_NAME build)"
	setup_board_auth
	require_cmd rsync
	if [ "$APP_PKG" = "rk_webrtc" ]; then
		local bin="$APP_OUT/bin/rk_webrtc"
		local init_src="$SDK_ROOT_DIR/project/solutions/uvc/rootfs/overlay/etc/init.d/S99webrtc"
		[ -f "$bin" ] || die "Missing $bin (run build first)"
		info "Deploying rk_webrtc -> ${BOARD_USER}@${BOARD_HOST}:/usr/bin/rk_webrtc"
		board_rsync -aH --no-times --checksum --numeric-ids --itemize-changes \
			-e "$(ssh_rsh_command)" "$bin" \
			"${BOARD_USER}@${BOARD_HOST}:/usr/bin/rk_webrtc" ||
			die "Failed to deploy rk_webrtc"
		if [ -f "$init_src" ]; then
			info "Deploying S99webrtc -> ${BOARD_USER}@${BOARD_HOST}:/etc/init.d/S99webrtc"
			board_rsync -aH --no-times --checksum --numeric-ids --itemize-changes \
				-e "$(ssh_rsh_command)" "$init_src" \
				"${BOARD_USER}@${BOARD_HOST}:/etc/init.d/S99webrtc" ||
				die "Failed to deploy S99webrtc"
		fi
		board_ssh "chmod 755 /usr/bin/rk_webrtc /etc/init.d/S99webrtc 2>/dev/null; sync" ||
			warn "Remote sync failed"
		info "Deploy complete (solution rootfs; run: $0 rk_webrtc run)"
		return
	fi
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
	if [ "$APP_PKG" = "rk_webrtc" ]; then
		local webrtc_args=""
		[ -n "${RK_WEBCAM_WIDTH:-}" ] && webrtc_args="$webrtc_args --width $RK_WEBCAM_WIDTH"
		[ -n "${RK_WEBCAM_HEIGHT:-}" ] && webrtc_args="$webrtc_args --height $RK_WEBCAM_HEIGHT"
		[ -n "${RK_WEBCAM_FPS:-}" ] && webrtc_args="$webrtc_args --fps $RK_WEBCAM_FPS"
		[ -n "${RK_WEBCAM_BITRATE:-}" ] && webrtc_args="$webrtc_args --bitrate $RK_WEBCAM_BITRATE"
		info "Starting UVC solution (S99uvc) and rk_webrtc attach frontend ..."
		board_ssh "set -e
if [ ! -x /usr/bin/rk_webrtc ]; then
	echo 'Missing /usr/bin/rk_webrtc; run deploy first' >&2
	exit 1
fi
if ! pidof rk_mpi_uvc >/dev/null 2>&1; then
	/etc/init.d/S99uvc start
	sleep 2
fi
if pidof rk_webrtc >/dev/null 2>&1; then
	killall rk_webrtc 2>/dev/null || true
	i=0
	while pidof rk_webrtc >/dev/null 2>&1 && [ \$i -lt 6 ]; do
		sleep 1
		i=\$((i + 1))
	done
fi
rm -f /tmp/rk_webrtc.log /tmp/rk_webrtc.pid
nohup /usr/bin/rk_webrtc $webrtc_args >/tmp/rk_webrtc.log 2>&1 </dev/null &
echo \$! > /tmp/rk_webrtc.pid
sleep 2
ps | grep -E 'rk_webrtc|rk_mpi_uvc' | grep -v grep || true
tail -n 20 /tmp/rk_webrtc.log 2>/dev/null || true"
		info "Open http://${BOARD_HOST}:8080/ in Chrome (UVC and WebRTC share the camera)"
		info "See logs with: $0 $APP_NAME status"
		return
	fi
	if [ "$APP_PKG" = "uvc_app_tiny" ]; then
		info "Starting rk_mpi_uvc directly on board ..."
		board_ssh "set -e
if [ ! -x /oem/usr/bin/rk_mpi_uvc ]; then
	echo 'Missing /oem/usr/bin/rk_mpi_uvc; run deploy first' >&2
	exit 1
fi
if pidof rk_mpi_uvc >/dev/null 2>&1; then
	echo 'App already running; run stop first to avoid duplicate RKMPI resources' >&2
	exit 1
fi
if [ -x /usr/sbin/luckfox-kmod-load.sh ]; then
	/usr/sbin/luckfox-kmod-load.sh
fi
if [ -x /usr/sbin/luckfox-usb-gadget.sh ]; then
	/usr/sbin/luckfox-usb-gadget.sh uvc-ncm-adb
elif [ -x /etc/init.d/S50usbdevice ]; then
	printf 'usb_uvc_en\nusb_ncm_en\n' > /tmp/.usb_config
	/etc/init.d/S50usbdevice restart
fi
cp -f /oem/usr/share/rkuvc.ini /tmp/rkuvc.ini
sync
nohup env HOME=/oem \\
	LD_LIBRARY_PATH=/oem/usr/lib:/oem/lib:/usr/lib:/lib \\
	PATH=/oem/usr/bin:/usr/sbin:/usr/bin:/sbin:/bin \\
	rk_mpi_uvc_log_level=2 \\
	/oem/usr/bin/rk_mpi_uvc -c /tmp/rkuvc.ini -a /oem/usr/share/iqfiles \\
	>/tmp/app.log 2>&1 </dev/null &
sleep 1
ps | grep -E 'rk_mpi_uvc' | grep -v grep || true"
		info "See logs with: $0 $APP_NAME status"
		return
	fi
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
ps | grep -E 'rk_mpi_uvc|RkLunch' | grep -v grep || true"
	info "See logs with: $0 $APP_NAME status"
}

do_stop() {
	setup_board_auth
	if [ "$APP_PKG" = "rk_webrtc" ]; then
		info "Stopping rk_webrtc on board (UVC solution stays running) ..."
		board_ssh "if pidof rk_webrtc >/dev/null 2>&1; then
	killall rk_webrtc 2>/dev/null || true
	i=0
	while pidof rk_webrtc >/dev/null 2>&1 && [ \$i -lt 6 ]; do
		sleep 1
		i=\$((i + 1))
	done
fi
rm -f /tmp/rk_webrtc.pid
echo 'webrtc: stopped (S99uvc remains running; use /etc/init.d/S99webrtc start to restore)'"
		return
	fi
	if [ "$APP_PKG" = "uvc_app_tiny" ]; then
		info "Stopping rk_mpi_uvc on board ..."
		board_ssh "if pidof rk_mpi_uvc >/dev/null 2>&1; then
	killall rk_mpi_uvc 2>/dev/null || true
	i=0
	while pidof rk_mpi_uvc >/dev/null 2>&1 && [ \$i -lt 10 ]; do
		sleep 1
		i=\$((i + 1))
	done
	if pidof rk_mpi_uvc >/dev/null 2>&1; then
		echo 'rk_mpi_uvc still running, sending SIGKILL' >&2
		killall -9 rk_mpi_uvc 2>/dev/null || true
		sleep 1
	fi
fi
if [ -x /usr/sbin/luckfox-usb-gadget.sh ]; then
	/usr/sbin/luckfox-usb-gadget.sh ncm-adb >/dev/null 2>&1 || true
elif [ -x /etc/init.d/S50usbdevice ]; then
	rm -f /tmp/.usb_config
	/etc/init.d/S50usbdevice restart
fi
echo stopped"
		return
	fi
	info "Stopping app on board ..."
	board_ssh "if [ -f /oem/usr/bin/RkLunch-stop.sh ]; then
	sh /oem/usr/bin/RkLunch-stop.sh
else
	killall rk_mpi_uvc 2>/dev/null || true
	killall RkLunch.sh 2>/dev/null || true
fi"
}

do_status() {
	setup_board_auth
	if [ "$APP_PKG" = "rk_webrtc" ]; then
		board_ssh "echo '--- processes ---'
ps | grep -E 'rk_webrtc|rk_mpi_uvc' | grep -v grep || true
echo '--- share sockets ---'
ls -l /tmp/rk_cam_h264.sock /tmp/rk_cam_h264_ctl.sock 2>/dev/null || true
echo '--- S99uvc / S99webrtc status ---'
/etc/init.d/S99uvc status 2>&1 || true
/etc/init.d/S99webrtc status 2>&1 || true
echo '--- /tmp/rk_webrtc.log ---'
tail -n 40 /tmp/rk_webrtc.log 2>/dev/null || true
echo '--- /tmp/app.log (webrtc share) ---'
grep -a 'webrtc share' /tmp/app.log 2>/dev/null | tail -n 20 || true"
		return
	fi
	board_ssh "echo '--- processes ---'
ps | grep -E 'rk_mpi_uvc|RkLunch' | grep -v grep || true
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
