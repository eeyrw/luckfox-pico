export RK_BOOT_MEDIUM=sd_card
export RK_UBOOT_DEFCONFIG_FRAGMENT="rk-emmc.config"
export RK_PARTITION_CMD_IN_ENV="32K(env),512K@32K(idblock),512K(uboot),32M(boot),256M(userdata),-(rootfs)"
export RK_PARTITION_FS_TYPE_CFG="rootfs@IGNORE@ext4,userdata@/userdata@ext4"
