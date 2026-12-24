################################################################################
#
# luckfox-rockchip-test
#
################################################################################

LUCKFOX_ROCKCHIP_TEST_VERSION = 1.0
LUCKFOX_ROCKCHIP_TEST_SITE = $(BR2_EXTERNAL_LUCKFOX_PATH)/package/luckfox-rockchip-test/files
LUCKFOX_ROCKCHIP_TEST_SITE_METHOD = local
LUCKFOX_ROCKCHIP_TEST_LICENSE = Proprietary
LUCKFOX_ROCKCHIP_TEST_DEPENDENCIES = luckfox-stressapptest memtester

define LUCKFOX_ROCKCHIP_TEST_CONFIGURE_CMDS
	:
endef

define LUCKFOX_ROCKCHIP_TEST_BUILD_CMDS
	:
endef

define LUCKFOX_ROCKCHIP_TEST_INSTALL_TARGET_CMDS
	$(INSTALL) -d -m 0755 $(TARGET_DIR)/rockchip_test
	cp -a $(@D)/rockchip_test/. $(TARGET_DIR)/rockchip_test/
	$(INSTALL) -D -m 0755 \
		$(@D)/rockchip_test/auto_reboot/S99_auto_reboot \
		$(TARGET_DIR)/etc/init.d/S99_auto_reboot
endef

$(eval $(generic-package))
