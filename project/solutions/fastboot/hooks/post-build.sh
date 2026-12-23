#!/bin/bash
# Fastboot solution post-build hook (shared by eMMC and SPI NAND/SLC NAND).
#
# Context provided by the core hook runner:
#   HOOK_STAGE_ROOTFS / HOOK_STAGE_USERDATA / HOOK_BOOT_MEDIUM
#   HOOK_BUILD_APP_TO_OEM_PARTITION

ROOTFS_DIR="${HOOK_STAGE_ROOTFS:?HOOK_STAGE_ROOTFS is not set}"
USERDATA_DIR="${HOOK_STAGE_USERDATA:?HOOK_STAGE_USERDATA is not set}"
BOOT_MEDIUM="${HOOK_BOOT_MEDIUM:-}"

function remove_spi_nand_data() {
	if [ "${HOOK_BUILD_APP_TO_OEM_PARTITION:-}" != "y" ]; then
		# delete except fastboot_server, keep the libraries it needs
		delete_except='.*/\|.*/fastboot_server'
		find "$ROOTFS_DIR/oem/usr/bin" -mindepth 1 ! -regex "$delete_except" -delete

		delete_except='.*/\|.*/librkaiq.so'
		find "$ROOTFS_DIR/oem/usr/lib" -mindepth 1 ! -regex "$delete_except" -delete

		local unused_in_oem=(
			"usr/ko/rk_vendor_storage.ko"
			"usr/ko/mtd_vendor_storage.ko"
			"usr/ko/rve.ko"
			"usr/ko/jbd2.ko"
			"usr/ko/mbcache.ko"
			"usr/ko/crc16.ko"
			"usr/ko/ext4.ko"
			"usr/ko/*.sh"
			"usr/lib/*.data"
			"/oem/usr/lib/*.so*"
			"/oem/usr/lib/*.md"
			"/oem/usr/lib/librkdemuxer.so"
			"/oem/usr/bin/j2s4b_dev"
		)

		local i
		for i in "${unused_in_oem[@]}"; do
			if [ -f "$ROOTFS_DIR/$i" ]; then
				rm -rf "$ROOTFS_DIR/oem/$i"
			fi
		done

		local unused_in_rootfs=(
			"lib/libatomic.so*"
			"etc/iqfiles/*"
			"etc/services"
			"etc/protocols"
			"lib/libstdc++.so.6.0.25-gdb.py"
			"lib/libitm.so*"
			"usr/share/udhcpc"
			"usr/bin/flash*"
			"usr/bin/dnsmasq"
			"usr/bin/hostapd"
			"usr/bin/iperf"
			"usr/bin/wifi_start.sh"
			"mnt/sdcard"
		)

		for i in "${unused_in_rootfs[@]}"; do
			if [ -f "$USERDATA_DIR/$i" ]; then
				rm -rf "$ROOTFS_DIR/$i"
			fi
		done

		# Disable S20linkmount; rewrite_script() references the renamed file.
		mv "$ROOTFS_DIR/etc/init.d/S20linkmount" "$ROOTFS_DIR/etc/init.d/_S20linkmount"
	fi
}

function copy_data() {
	# For writable data, package them into the userdata partition.
	mkdir -p "$USERDATA_DIR"
}

function change_mode() {
	chmod a+x "$ROOTFS_DIR/usr/bin/usb_config.sh"
}

function rewrite_script() {
	local linkmount_start

	if [ "$BOOT_MEDIUM" = "spi_nand" ] || [ "$BOOT_MEDIUM" = "slc_nand" ]; then
		linkmount_start='sh /etc/init.d/_S20linkmount start &>/dev/null &'
	else
		linkmount_start=$'sleep 0.5\nsh /etc/init.d/S20linkmount start &\nsleep 0.5'
	fi

	# export default rk_log_level for app
	echo "export rt_log_level=4" >>"$ROOTFS_DIR/etc/profile.d/RkEnv.sh"

	# remove unused scripts
	rm -f "$ROOTFS_DIR"/etc/init.d/S21appinit*
	rm -f "$ROOTFS_DIR"/etc/init.d/S20urandom*

	# rewrite rcS
	cat >"$ROOTFS_DIR/etc/init.d/rcS" <<EOF
#!/bin/sh
echo 256 > /proc/sys/kernel/threads-max

if [ -f "/etc/profile.d/RkEnv.sh" ]; then
	source /etc/profile.d/RkEnv.sh
fi

echo "start server" > /dev/kmsg
test -n "\$persist_camera_engine_log" && \\
	fastboot_server &>/tmp/rkaiq0.log || \\
	fastboot_server &>/tmp/fastboot_dbg.log &

cd /oem/usr/ko
test ! -f jbd2.ko || insmod jbd2.ko
test ! -f crc16.ko || insmod crc16.ko
test ! -f mbcache.ko || insmod mbcache.ko
test ! -f ext4.ko || insmod ext4.ko
test ! -f dw_mmc-rockchip.ko || insmod dw_mmc-rockchip.ko
${linkmount_start}

echo "start app" > /dev/kmsg

test ! -f snd-soc-rv1106.ko || insmod snd-soc-rv1106.ko
test ! -f rknpu.ko || insmod rknpu.ko

test ! -f usb-common.ko || insmod usb-common.ko
test ! -f udc-core.ko || insmod udc-core.ko
test ! -f dwc3-of-simple.ko || insmod dwc3-of-simple.ko
test ! -f dwc3.ko || insmod dwc3.ko
test ! -f phy-rockchip-inno-usb2.ko || insmod phy-rockchip-inno-usb2.ko
test ! -f libcomposite.ko || insmod libcomposite.ko
test ! -f usb_f_uvc.ko || insmod usb_f_uvc.ko

ifconfig eth0 up
EOF
	chmod +x "$ROOTFS_DIR/etc/init.d/rcS"

	# rewrite rcK
	cat >"$ROOTFS_DIR/etc/init.d/rcK" <<'EOF'
#!/bin/sh
echo "Start to killall task!!!"

killall fastboot_server
killall rkwifi_server
umount /data
EOF
	chmod +x "$ROOTFS_DIR/etc/init.d/rcK"

	# rewrite profile
	cat >"$ROOTFS_DIR/etc/profile" <<'EOF'
export PATH="/bin:/sbin:/usr/bin:/usr/sbin"

if [ "$PS1" ]; then
	if [ "`id -u`" -eq 0 ]; then
		export PS1='[\u@\h \W]# '
	else
		export PS1='[\u@\h \W]$ '
	fi
fi

export PAGER='/bin/more '
export EDITOR='/bin/vi'

# Source configuration files from /etc/profile.d
for i in /etc/profile.d/*.sh ; do
	if [ -r "$i" ]; then
		. $i
	fi
	unset i
done
EOF
	chmod +x "$ROOTFS_DIR/etc/profile"

	cat >"$ROOTFS_DIR/etc/hostname" <<'EOF'
luckfox
EOF
}

if [ "$BOOT_MEDIUM" = "spi_nand" ] || [ "$BOOT_MEDIUM" = "slc_nand" ]; then
	remove_spi_nand_data
fi
copy_data
change_mode
rewrite_script
