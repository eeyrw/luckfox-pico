export RK_BOOT_MEDIUM=spi_nand
export RK_UBOOT_DEFCONFIG_FRAGMENT="rk-sfc.config"
PARTITION_FS_ORDER="rootfs oem userdata"
set_partition_table \
	env:256K:raw \
	idblock:256K@256K:raw \
	uboot:512K:raw \
	boot:4M:fit \
	oem:30M:ubifs:/oem \
	userdata:6M:ubifs:/userdata \
	rootfs:85M:ubifs:IGNORE
