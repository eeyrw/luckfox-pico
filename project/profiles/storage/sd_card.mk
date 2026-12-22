export RK_BOOT_MEDIUM=sd_card
export RK_UBOOT_DEFCONFIG_FRAGMENT="rk-emmc.config"
PARTITION_FS_ORDER="rootfs userdata oem"
set_partition_table \
	env:32K:raw \
	idblock:512K@32K:raw \
	uboot:512K:raw \
	boot:32M:fit \
	userdata:256M:ext4:/userdata \
	rootfs:-:ext4:IGNORE
