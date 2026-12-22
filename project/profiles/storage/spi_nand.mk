export RK_BOOT_MEDIUM=spi_nand
export RK_UBOOT_DEFCONFIG_FRAGMENT="rk-sfc.config"
export RK_PARTITION_CMD_IN_ENV="256K(env),256K@256K(idblock),512K(uboot),4M(boot),30M(oem),6M(userdata),85M(rootfs)"
export RK_PARTITION_FS_TYPE_CFG="rootfs@IGNORE@ubifs,oem@/oem@ubifs,userdata@/userdata@ubifs"
