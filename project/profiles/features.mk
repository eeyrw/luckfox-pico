# Reusable feature switches for the layered board configuration model.

load_profile_feature() {
	case "$1" in
	86panel)
		append_var RK_POST_OVERLAY "overlay-luckfox-buildroot-86panel"
		;;
	base_overlay)
		append_var RK_POST_OVERLAY "overlay-luckfox-buildroot-init overlay-luckfox-buildroot-shadow"
		;;
	bt)
		append_var RK_KERNEL_DEFCONFIG_FRAGMENT "rv1106-bt.config"
		;;
	config_overlay)
		append_var RK_POST_OVERLAY "overlay-luckfox-config"
		;;
	gt911)
		append_var RK_KERNEL_DEFCONFIG_FRAGMENT "rv1106-gt911-module.config"
		;;
	w_defconfig)
		export RK_BUILDROOT_DEFCONFIG=luckfox_pico_w_defconfig
		;;
	nocsi)
		export RK_PRE_BUILD_OEM_SCRIPT=luckfox-buildroot-nocsi-oem-pre.sh
		;;
	ppp_sim7600g)
		append_var RK_POST_OVERLAY "overlay-luckfox-ppp overlay-luckfox-buildroot-sim7600g"
		append_var RK_KERNEL_DEFCONFIG_FRAGMENT "luckfox_rv1106-wwan-ndis-ppp.config"
		;;
	rgb)
		append_var RK_POST_OVERLAY "overlay-luckfox-buildroot-rgb"
		append_var RK_UBOOT_DEFCONFIG_FRAGMENT "rv1106-luckfox-rgb-reset.config"
		;;
	webbee)
		append_var RK_POST_OVERLAY "overlay-luckfox-buildroot-webbee"
		;;
	wifibt)
		append_var RK_POST_OVERLAY "overlay-luckfox-wifibt-firmware"
		;;
	wifi)
		export RK_ENABLE_WIFI=y
		;;
	st7565)
		# Pro Max dual ST7565 GLCD: panel driver module, fbcon/fbdev disabled
		# and DRM KMS direct camera preview autostart.
		project_add_kernel_source_overlay "boards/rv1106/luckfox-pico-pro-max/linux/overlay"
		append_var RK_KERNEL_DEFCONFIG_FRAGMENT "rv1106-st7565-dual.config"
		append_var RK_POST_OVERLAY "overlay-luckfox-buildroot-pro-max-st7565"
		;;
	*)
		echo "config_model: unknown feature '$1'" >&2
		return 1
		;;
	esac
}
