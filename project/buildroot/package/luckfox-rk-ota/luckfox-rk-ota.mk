################################################################################
#
# luckfox-rk-ota
#
################################################################################

LUCKFOX_RK_OTA_VERSION = 1.0
LUCKFOX_RK_OTA_SITE = $(BR2_EXTERNAL_LUCKFOX_PATH)/package/luckfox-rk-ota/src
LUCKFOX_RK_OTA_SITE_METHOD = local
LUCKFOX_RK_OTA_LICENSE = Proprietary
LUCKFOX_RK_OTA_DEPENDENCIES = openssl zlib

define LUCKFOX_RK_OTA_BUILD_CMDS
	$(TARGET_CXX) $(TARGET_CXXFLAGS) -DRETRY_BOOT=ON \
		-I$(@D) \
		$(@D)/mtdutils.c $(@D)/md5sum.cpp \
		$(@D)/bootloader.cpp $(@D)/main.cpp \
		-o $(@D)/rk_ota \
		$(TARGET_LDFLAGS) -lz -lcrypto -lssl
endef

define LUCKFOX_RK_OTA_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/rk_ota $(TARGET_DIR)/usr/bin/rk_ota
endef

$(eval $(generic-package))
