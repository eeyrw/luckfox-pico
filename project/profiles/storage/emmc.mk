export RK_BOOT_MEDIUM=emmc
export RK_UBOOT_DEFCONFIG_FRAGMENT="rk-emmc.config"
PARTITION_FS_ORDER="rootfs userdata oem"
set_partition_table \
	env:32K:raw \
	idblock:512K@32K:raw \
	uboot:256K:raw \
	boot:32M:fit \
	oem:512M:ext4:/oem \
	userdata:256M:ext4:/userdata \
	rootfs:6G:ext4:IGNORE
