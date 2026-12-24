################################################################################
#
# luckfox-stressapptest
#
################################################################################

LUCKFOX_STRESSAPPTEST_VERSION = 1.0.9
LUCKFOX_STRESSAPPTEST_SITE = $(BR2_EXTERNAL_LUCKFOX_PATH)/package/luckfox-stressapptest/src
LUCKFOX_STRESSAPPTEST_SITE_METHOD = local
LUCKFOX_STRESSAPPTEST_LICENSE = Apache-2.0
LUCKFOX_STRESSAPPTEST_LICENSE_FILES = COPYING

# Upstream configure only recognizes *armv7a*, while the external
# toolchain triple canonicalizes to host_cpu=arm.  Keep the existing
# boardtools behavior with a one-line configure tweak.
define LUCKFOX_STRESSAPPTEST_FIX_ARM_HOST
	$(SED) 's/\*armv7a\*)/*arm*)/' $(@D)/configure
endef
LUCKFOX_STRESSAPPTEST_POST_RSYNC_HOOKS += LUCKFOX_STRESSAPPTEST_FIX_ARM_HOST

define LUCKFOX_STRESSAPPTEST_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/src/stressapptest $(TARGET_DIR)/bin/stressapptest
endef

$(eval $(autotools-package))
