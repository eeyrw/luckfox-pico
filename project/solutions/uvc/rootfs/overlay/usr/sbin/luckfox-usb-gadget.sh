#!/bin/sh
# Clean configfs USB gadget for Luckfox RV1106.
#
# Supported profiles (only the functions needed by this SBC):
#   ncm-adb       CDC-NCM + ADB (default at boot, no UVC until app runs)
#   uvc-ncm-adb   UVC + CDC-NCM + ADB (used while rk_mpi_uvc is active)
#   ncm           CDC-NCM only
#   uvc-ncm       UVC + CDC-NCM only
#
# MTP / UMS / UAC / RNDIS / HID / Android uevent watchers are not used.
# Note: this kernel's f_uvc deactivates the composite gadget until userspace
# opens and subscribes to the UVC output device, so the host enumerates the
# UVC+ADB+NCM composite only after rk_mpi_uvc starts.

set -u

USB_ATTR=0x409
USB_GROUP=rockchip
USB_SKELETON=b.1
CONFIGFS_DIR=/sys/kernel/config
GADGET_DIR=$CONFIGFS_DIR/usb_gadget/$USB_GROUP
FUNCTIONS_DIR=$GADGET_DIR/functions
CONFIGS_DIR=$GADGET_DIR/configs/$USB_SKELETON
UVC_DIR=$FUNCTIONS_DIR/uvc.gs6
UVC_STREAMING_DIR=$UVC_DIR/streaming
UVC_CONTROL_DIR=$UVC_DIR/control
UVC_M_DIR=$UVC_STREAMING_DIR/mjpeg/m
UVC_F264_DIR=$UVC_STREAMING_DIR/framebased/f1
UVC_F265_DIR=$UVC_STREAMING_DIR/framebased/f2
NCM_DIR=$FUNCTIONS_DIR/ncm.gs0
ADB_DIR=$FUNCTIONS_DIR/ffs.adb
FFS_MOUNT=/dev/usb-ffs/adb
DEFAULT_MODE_FILE=/etc/luckfox-usb-gadget.mode
USB_NET_IP=172.32.0.93

ensure_dir() {
	[ -d "$1" ] || mkdir -p "$1"
}

ensure_link() {
	[ -L "$1" ] || ln -s "$2" "$1"
}

program_kill() {
	pid=$(pidof "$1" 2>/dev/null || true)
	[ -n "$pid" ] || return 0
	kill -9 $pid 2>/dev/null || true
	i=0
	while pidof "$1" >/dev/null 2>&1 && [ "$i" -lt 20 ]; do
		usleep 50000 2>/dev/null || sleep 1
		i=$((i + 1))
	done
}

cleanup_uvc_function() {
	[ -d "$UVC_DIR" ] || return 0

	# Remove symlinks and custom subdirectories, then let configfs remove the
	# function instance. Reusing an old uvc.gs6 instance triggers a kobject
	# double-init in this vendor f_uvc on the second bind.
	find "$UVC_DIR" -type l -exec rm -f {} \; 2>/dev/null || true
	for d in "$UVC_M_DIR" "$UVC_F264_DIR" "$UVC_F265_DIR"; do
		for f in 480p 720p 1080p; do
			[ -d "$d/$f" ] && rmdir "$d/$f" 2>/dev/null || true
		done
	done
	[ -d "$UVC_CONTROL_DIR/header/h" ] && rmdir "$UVC_CONTROL_DIR/header/h" 2>/dev/null || true
	[ -d "$UVC_STREAMING_DIR/header/h" ] && rmdir "$UVC_STREAMING_DIR/header/h" 2>/dev/null || true
	[ -d "$UVC_M_DIR" ] && rmdir "$UVC_M_DIR" 2>/dev/null || true
	[ -d "$UVC_F264_DIR" ] && rmdir "$UVC_F264_DIR" 2>/dev/null || true
	[ -d "$UVC_F265_DIR" ] && rmdir "$UVC_F265_DIR" 2>/dev/null || true
	rmdir "$UVC_DIR" 2>/dev/null || true
}

teardown_gadget() {
	if [ -d "$GADGET_DIR" ]; then
		if [ -e "$GADGET_DIR/UDC" ] && [ "$(cat "$GADGET_DIR/UDC" 2>/dev/null)" != "" ]; then
			echo "" > "$GADGET_DIR/UDC" 2>/dev/null || true
			sleep 0.2
		fi
		for link in "$GADGET_DIR"/configs/*/f*; do
			[ -L "$link" ] && rm -f "$link"
		done
		[ -L "$GADGET_DIR/os_desc/b.1" ] && rm -f "$GADGET_DIR/os_desc/b.1"
		# Keep the FunctionFS mount and ffs.adb function instance alive;
		# only stop adbd like the reference Android gadget flow. Removing them
		# while adbd/FFS is active can leave FFS state that crashes on rebind.
		program_kill adbd
		cleanup_uvc_function
	fi
}

configfs_init() {
	if ! mountpoint -q "$CONFIGFS_DIR" 2>/dev/null; then
		mount -t configfs none "$CONFIGFS_DIR" 2>/dev/null || true
	fi

	ensure_dir "$GADGET_DIR/strings/$USB_ATTR"
	ensure_dir "$GADGET_DIR/configs/$USB_SKELETON/strings/$USB_ATTR"
	ensure_dir "$FUNCTIONS_DIR"

	echo 0x2207 > "$GADGET_DIR/idVendor"
	echo 0x0310 > "$GADGET_DIR/bcdDevice"
	echo 0x0200 > "$GADGET_DIR/bcdUSB"
	echo 0x0019 > "$GADGET_DIR/idProduct"

	serial=$(awk '/^Serial/{print $3}' /proc/cpuinfo 2>/dev/null | head -n 1)
	[ -n "$serial" ] || serial=0123456789ABCDEF
	echo "$serial" > "$GADGET_DIR/strings/$USB_ATTR/serialnumber"
	echo "rockchip" > "$GADGET_DIR/strings/$USB_ATTR/manufacturer"
	echo "rk3xxx" > "$GADGET_DIR/strings/$USB_ATTR/product"
	echo 500 > "$CONFIGS_DIR/MaxPower"

	if [ -d "$GADGET_DIR/os_desc" ]; then
		echo 0x1 > "$GADGET_DIR/os_desc/b_vendor_code" 2>/dev/null || true
		echo "MSFT100" > "$GADGET_DIR/os_desc/qw_sign" 2>/dev/null || true
		[ -L "$GADGET_DIR/os_desc/b.1" ] || \
			ln -s "$CONFIGS_DIR" "$GADGET_DIR/os_desc/b.1" 2>/dev/null || true
	fi
}

configure_uvc_resolution_mjpeg() {
	W=$1
	H=$2
	DIR=$UVC_M_DIR/${H}p
	ensure_dir "$DIR"
	echo "$W" > "$DIR/wWidth"
	echo "$H" > "$DIR/wHeight"
	echo 333333 > "$DIR/dwDefaultFrameInterval"
	echo $((W * H * 20)) > "$DIR/dwMinBitRate"
	echo $((W * H * 20)) > "$DIR/dwMaxBitRate"
	echo $((W * H * 2)) > "$DIR/dwMaxVideoFrameBufferSize"
	printf '333333\n666666\n1000000\n2000000\n' > "$DIR/dwFrameInterval"
}

configure_uvc_resolution_h264() {
	W=$1
	H=$2
	DIR=$UVC_F264_DIR/${H}p
	ensure_dir "$DIR"
	echo "$W" > "$DIR/wWidth"
	echo "$H" > "$DIR/wHeight"
	echo 333333 > "$DIR/dwDefaultFrameInterval"
	echo $((W * H * 10)) > "$DIR/dwMinBitRate"
	echo $((W * H * 10)) > "$DIR/dwMaxBitRate"
	printf '333333\n400000\n500000\n666666\n1000000\n2000000\n' > "$DIR/dwFrameInterval"
	printf '\110\062\066\064\000\000\020\000\200\000\000\252\000\070\233\161' > "$UVC_F264_DIR/guidFormat"
}

configure_uvc_resolution_h265() {
	W=$1
	H=$2
	DIR=$UVC_F265_DIR/${H}p
	ensure_dir "$DIR"
	echo "$W" > "$DIR/wWidth"
	echo "$H" > "$DIR/wHeight"
	echo 333333 > "$DIR/dwDefaultFrameInterval"
	echo $((W * H * 10)) > "$DIR/dwMinBitRate"
	echo $((W * H * 10)) > "$DIR/dwMaxBitRate"
	printf '333333\n400000\n500000\n666666\n' > "$DIR/dwFrameInterval"
	printf '\110\062\066\065\000\000\020\000\200\000\000\252\000\070\233\161' > "$UVC_F265_DIR/guidFormat"
}

setup_uvc() {
	ensure_dir "$UVC_DIR"
	echo 3072 > "$UVC_DIR/streaming_maxpacket"
	echo 2 > "$UVC_DIR/uvc_num_request" 2>/dev/null || true

	ensure_dir "$UVC_CONTROL_DIR/header/h"
	ensure_link "$UVC_CONTROL_DIR/class/fs/h" "$UVC_CONTROL_DIR/header/h"
	ensure_link "$UVC_CONTROL_DIR/class/ss/h" "$UVC_CONTROL_DIR/header/h"

	ensure_dir "$UVC_M_DIR"
	configure_uvc_resolution_mjpeg 640 480
	configure_uvc_resolution_mjpeg 1280 720
	configure_uvc_resolution_mjpeg 1920 1080

	ensure_dir "$UVC_F264_DIR"
	configure_uvc_resolution_h264 640 480
	configure_uvc_resolution_h264 1280 720
	configure_uvc_resolution_h264 1920 1080

	ensure_dir "$UVC_F265_DIR"
	configure_uvc_resolution_h265 640 480
	configure_uvc_resolution_h265 1280 720
	configure_uvc_resolution_h265 1920 1080

	ensure_dir "$UVC_STREAMING_DIR/header/h"
	ensure_link "$UVC_STREAMING_DIR/header/h/m" "$UVC_M_DIR"
	ensure_link "$UVC_STREAMING_DIR/header/h/f1" "$UVC_F264_DIR"
	ensure_link "$UVC_STREAMING_DIR/header/h/f2" "$UVC_F265_DIR"
	ensure_link "$UVC_STREAMING_DIR/class/fs/h" "$UVC_STREAMING_DIR/header/h"
	ensure_link "$UVC_STREAMING_DIR/class/hs/h" "$UVC_STREAMING_DIR/header/h"
	ensure_link "$UVC_STREAMING_DIR/class/ss/h" "$UVC_STREAMING_DIR/header/h"
}

setup_ncm() {
	ensure_dir "$NCM_DIR"

	# Keep both sides of the CDC-NCM link stable across boots.  Derive the
	# lower 5 bytes from the SoC serial and use locally administered unicast
	# prefixes: 02 for the gadget side (usb0), 06 for the host side.
	serial=$(awk '/^Serial[[:space:]]*:/{print $3; exit}' /proc/cpuinfo 2>/dev/null)
	serial=$(printf '%s' "$serial" | tr 'A-F' 'a-f')
	case "$serial" in
	"" | *[!0-9a-f]*)
		serial="1a7dda7113"
		;;
	esac
	[ "${#serial}" -ge 10 ] || serial="1a7dda7113"
	mac_body=$(printf '%s' "$serial" | tail -c 10 | sed 's/\(..\)/\1:/g; s/:$//')
	if [ -n "$mac_body" ]; then
		printf '02:%s\n' "$mac_body" > "$NCM_DIR/dev_addr" 2>/dev/null || \
			echo "luckfox-usb-gadget: failed to set ncm dev_addr" >&2
		printf '06:%s\n' "$mac_body" > "$NCM_DIR/host_addr" 2>/dev/null || \
			echo "luckfox-usb-gadget: failed to set ncm host_addr" >&2
	fi
}

prepare_adb() {
	ensure_dir "$ADB_DIR"
	ensure_dir "$FFS_MOUNT"
	chmod 0770 "$FFS_MOUNT" 2>/dev/null || true
	if ! mountpoint -q "$FFS_MOUNT" 2>/dev/null; then
		mount -o uid=2000,gid=2000 -t functionfs adb "$FFS_MOUNT" || {
			echo "luckfox-usb-gadget: failed to mount FunctionFS adb" >&2
			return 1
		}
	fi
	if ! pidof adbd >/dev/null 2>&1; then
		start-stop-daemon --start --quiet --background --exec /usr/bin/adbd
	fi
	i=0
	while [ "$i" -lt 50 ]; do
		if pidof adbd >/dev/null 2>&1 &&
			[ -e "$FFS_MOUNT/ep1" ] && [ -e "$FFS_MOUNT/ep2" ]; then
			return 0
		fi
		usleep 100000 2>/dev/null || sleep 1
		i=$((i + 1))
	done
	echo "luckfox-usb-gadget: adbd/FunctionFS descriptors not ready" >&2
	return 1
}

setup_gadget() {
	MODE=$1
	WITH_UVC=0
	WITH_ADB=0
	case "$MODE" in
	ncm)
		;;
	ncm-adb)
		WITH_ADB=1
		;;
	uvc-ncm)
		WITH_UVC=1
		;;
	uvc-ncm-adb)
		WITH_UVC=1
		WITH_ADB=1
		;;
	*)
		echo "luckfox-usb-gadget: unsupported mode '$MODE'" >&2
		exit 1
		;;
	esac

	teardown_gadget
	configfs_init

	idx=1
	if [ "$WITH_UVC" = 1 ]; then
		setup_uvc
		ln -s "$UVC_DIR" "$CONFIGS_DIR/f$idx"
		idx=$((idx + 1))
	fi

	setup_ncm
	ln -s "$NCM_DIR" "$CONFIGS_DIR/f$idx"
	idx=$((idx + 1))

	if [ "$WITH_ADB" = 1 ]; then
		ensure_dir "$ADB_DIR"
		ln -s "$ADB_DIR" "$CONFIGS_DIR/f$idx"
		idx=$((idx + 1))
		prepare_adb || exit 1
	fi

	case "$MODE" in
	ncm) config_name=ncm ;;
	ncm-adb) config_name=ncm_adb ;;
	uvc-ncm) config_name=uvc_ncm ;;
	uvc-ncm-adb) config_name=uvc_ncm_adb ;;
	esac
	echo "$config_name" > "$CONFIGS_DIR/strings/$USB_ATTR/configuration"

	udc=$(ls /sys/class/udc 2>/dev/null | head -n 1)
	if [ -z "$udc" ]; then
		echo "luckfox-usb-gadget: no UDC found" >&2
		exit 1
	fi
	if ! echo "$udc" > "$GADGET_DIR/UDC"; then
		echo "luckfox-usb-gadget: failed to bind UDC $udc for mode $MODE" >&2
		exit 1
	fi

	if [ "$WITH_UVC" = 0 ]; then
		i=0
		while [ "$i" -lt 10 ]; do
			[ -d /sys/class/net/usb0 ] && break
			sleep 0.5
			i=$((i + 1))
		done
		if [ -d /sys/class/net/usb0 ]; then
			ifconfig usb0 "$USB_NET_IP" netmask 255.255.255.0 up 2>/dev/null || \
				ifconfig usb0 "$USB_NET_IP" up 2>/dev/null || true
		fi
	fi

	echo "luckfox-usb-gadget: mode=$MODE udc=$udc"
}

case "${1:-start}" in
start)
	mode=$(cat "$DEFAULT_MODE_FILE" 2>/dev/null | head -n 1)
	[ -n "$mode" ] || mode=ncm-adb
	setup_gadget "$mode"
	;;
stop)
	teardown_gadget
	echo "luckfox-usb-gadget: stopped"
	;;
restart|reload)
	teardown_gadget
	sleep 0.5
	mode=$(cat "$DEFAULT_MODE_FILE" 2>/dev/null | head -n 1)
	[ -n "$mode" ] || mode=ncm-adb
	setup_gadget "$mode"
	;;
ncm|ncm-adb|uvc-ncm|uvc-ncm-adb)
	setup_gadget "$1"
	;;
*)
	echo "Usage: $0 {start|stop|restart|ncm|ncm-adb|uvc-ncm|uvc-ncm-adb}" >&2
	exit 1
	;;
esac
