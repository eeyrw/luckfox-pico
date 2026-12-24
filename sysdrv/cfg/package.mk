
# Enable build eudev
CONFIG_SYSDRV_ENABLE_EUDEV=y
$(eval $(call MACRO_CHECK_ENABLE_PKG, RK_ENABLE_EUDEV))


# Enable build adbd debug tool
CONFIG_SYSDRV_ENABLE_ADBD=y
$(eval $(call MACRO_CHECK_ENABLE_PKG, RK_ENABLE_ADBD))


# Enable build gdb and gdbserver debug tool
CONFIG_SYSDRV_ENABLE_GDB=y
$(eval $(call MACRO_CHECK_ENABLE_PKG, RK_ENABLE_GDB))


# Enable build wifi
CONFIG_SYSDRV_ENABLE_WIFI=n
$(eval $(call MACRO_CHECK_ENABLE_PKG, RK_ENABLE_WIFI))

# Delete build-only options that no longer have a legacy boardtools path.
# Buildroot targets still consume RK_ENABLE_* through config_model fragments.

# Enable build motor
CONFIG_SYSDRV_ENABLE_MOTOR=n
$(eval $(call MACRO_CHECK_ENABLE_PKG, RK_ENABLE_MOTOR))

# Enable build rndis
CONFIG_SYSDRV_ENABLE_RNDIS=n
$(eval $(call MACRO_CHECK_ENABLE_PKG, RK_ENABLE_RNDIS))
