# Storage profiles: medium + U-Boot storage fragment + single partition table.

load_storage_profile() {
	case "$1" in
	emmc)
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
		;;
	sd_card)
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
		;;
	sd_card_256k)
		# SD card layouts used by Mini/Plus/WebBee/ProMax (256K U-Boot slot).
		export RK_BOOT_MEDIUM=sd_card
		export RK_UBOOT_DEFCONFIG_FRAGMENT="rk-emmc.config"
		PARTITION_FS_ORDER="rootfs userdata oem"
		set_partition_table \
			env:32K:raw \
			idblock:512K@32K:raw \
			uboot:256K:raw \
			boot:32M:fit \
			userdata:256M:ext4:/userdata \
			rootfs:-:ext4:IGNORE
		;;
	spi_nand)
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
		;;
	spi_nand_pro_max)
		# Pro Max IPC SPI NAND layout (larger rootfs/oem for camera + RT variants).
		export RK_BOOT_MEDIUM=spi_nand
		export RK_UBOOT_DEFCONFIG_FRAGMENT="rk-sfc.config"
		PARTITION_FS_ORDER="rootfs oem userdata"
		set_partition_table \
			env:256K:raw \
			idblock:256K@256K:raw \
			uboot:512K:raw \
			boot:4M:fit \
			oem:30M:ubifs:/oem \
			userdata:10M:ubifs:/userdata \
			rootfs:210M:ubifs:IGNORE
		;;
	*)
		echo "config_model: unknown storage profile '$1'" >&2
		return 1
		;;
	esac
}
