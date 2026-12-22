#!/bin/sh
export HOME=/oem
export PATH=$PATH:/oem/usr/bin:/oem/usr/sbin
export LD_LIBRARY_PATH=/oem/usr/lib:/oem/lib:$LD_LIBRARY_PATH
USB_NET_IP=172.32.0.93

setup_usb() {
	# Keep the SBC USB gadget manager (S50usbdevice) in control and just
	# select UVC + CDC-NCM, so USB camera and standard USB network coexist.
	killall S99usb0config 2>/dev/null
	if [ -x /etc/init.d/S50usbdevice ]; then
		cat > /tmp/.usb_config <<EOC
usb_uvc_en
usb_ncm_en
EOC
		/etc/init.d/S50usbdevice restart
	elif [ -x /oem/usr/bin/usb_config.sh ]; then
		/oem/usr/bin/usb_config.sh ncm
	fi
	sleep 1
	ifconfig usb0 "$USB_NET_IP" netmask 255.255.255.0 up 2>/dev/null
}

start_uvc() {
	if [ -d "/oem/usr/share/iqfiles" ]; then
		/oem/usr/bin/rk_mpi_uvc -c /tmp/rkuvc.ini -a /oem/usr/share/iqfiles &
	else
		/oem/usr/bin/rk_mpi_uvc -c /tmp/rkuvc.ini &
	fi
}

check_usb_state()
{
	if [ ! -f "/oem/usr/bin/rk_mpi_uvc" ] && [ ! -f "/usr/bin/rk_mpi_uvc" ]; then
		return 1
	fi
	PID=$(ps | grep rk_mpi_uvc | grep -v grep | wc -l)
	if [ "$PID" -le 0 ]; then
		echo "exit rk_mpi_uvc, restart for uvc recovery..."
		setup_usb
		start_uvc
	fi
}

post_chk()
{
	# ensure /userdata mount done
	cnt=0
	while [ $cnt -lt 30 ];
	do
		cnt=$(( cnt + 1 ))
		if mount | grep -w userdata; then
			break
		fi
		sleep .1
	done

	# if ko exist, install ko first
	default_ko_dir=/ko
	if [ -f "/oem/usr/ko/insmod_ko.sh" ]; then
		default_ko_dir=/oem/usr/ko
	fi
	if [ -f "$default_ko_dir/insmod_ko.sh" ]; then
		cd "$default_ko_dir" && sh insmod_ko.sh && cd -
	fi

	rkuvc_ini=/tmp/rkuvc.ini
	default_rkuvc_ini=/usr/share/rkuvc.ini
	if [ ! -f "$default_rkuvc_ini" ]; then
		default_rkuvc_ini=/oem/usr/share/rkuvc.ini
	fi
	if [ ! -f "$default_rkuvc_ini" ]; then
		echo "Error: not found rkuvc.ini !!!"
		exit 1
	fi
	if [ ! -f "$rkuvc_ini" ]; then
		cp "$default_rkuvc_ini" "$rkuvc_ini"
	fi

	export rt_log_level=3
	export rk_mpi_uvc_log_level=2
	export uac_app_log_level=2

	touch /tmp/uvc_no_timeout
	setup_usb
	ifconfig lo 127.0.0.1
	start_uvc

	while true
	do
		sleep 2
		if [ -f "/tmp/uvc_stop_check" ]; then
			echo " stop check usb state sh " && break
		else
			check_usb_state
		fi

		if [ -f "/tmp/reboot_loader" ]; then
			echo "exec rk-reboot loader cmd..."
			rk-reboot loader &
		fi
	done
}

start_app()
{
	if pidof rk_mpi_uvc >/dev/null 2>&1; then
		echo "uvc app already running; skip duplicate start"
		return
	fi
	echo "##### start uvc app ..."
	post_chk &
}

ulimit -c unlimited
echo "/data/core-%p-%e" > /proc/sys/kernel/core_pattern

start_app
