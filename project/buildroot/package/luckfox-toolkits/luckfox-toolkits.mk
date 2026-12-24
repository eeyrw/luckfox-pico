################################################################################
#
# luckfox-toolkits
#
################################################################################

LUCKFOX_TOOLKITS_VERSION = 1.0
LUCKFOX_TOOLKITS_SITE = $(BR2_EXTERNAL_LUCKFOX_PATH)/package/luckfox-toolkits/src
LUCKFOX_TOOLKITS_SITE_METHOD = local
LUCKFOX_TOOLKITS_LICENSE = Proprietary

define LUCKFOX_TOOLKITS_BUILD_CMDS
	$(TARGET_CC) $(TARGET_CFLAGS) -Os $(@D)/io.c -o $(@D)/io $(TARGET_LDFLAGS)
	$(TARGET_CC) $(TARGET_CFLAGS) -Os $(@D)/rk-reboot.c -o $(@D)/rk-reboot $(TARGET_LDFLAGS)
endef

define LUCKFOX_TOOLKITS_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/io $(TARGET_DIR)/usr/bin/io
	$(INSTALL) -D -m 0755 $(@D)/rk-reboot $(TARGET_DIR)/usr/bin/rk-reboot
endef

$(eval $(generic-package))
