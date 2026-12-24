################################################################################
#
# luckfox-idb-bootconfig
#
################################################################################

LUCKFOX_IDB_BOOTCONFIG_VERSION = 1.0
LUCKFOX_IDB_BOOTCONFIG_SITE = $(BR2_EXTERNAL_LUCKFOX_PATH)/package/luckfox-idb-bootconfig/src
LUCKFOX_IDB_BOOTCONFIG_SITE_METHOD = local
LUCKFOX_IDB_BOOTCONFIG_LICENSE = Proprietary

define LUCKFOX_IDB_BOOTCONFIG_BUILD_CMDS
	$(TARGET_CC) $(TARGET_CFLAGS) -Os -DRV1106_RV1103 \
		$(@D)/idb_bootconfig.c -o $(@D)/idb_bootconfig $(TARGET_LDFLAGS)
endef

define LUCKFOX_IDB_BOOTCONFIG_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/idb_bootconfig $(TARGET_DIR)/bin/idb_bootconfig
	$(INSTALL) -D -m 0755 $(@D)/S80idb_bootconfig \
		$(TARGET_DIR)/etc/init.d/S80idb_bootconfig
endef

$(eval $(generic-package))
