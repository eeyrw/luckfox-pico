SYSDRV_DIR=$(shell pwd)

include $(abspath $(SYSDRV_DIR)/../project/mk/board_config.mk)

export LC_ALL=C
SHELL:=/bin/bash
MAKE=make
AT?=@

include $(SYSDRV_DIR)/mk/config.mk
include $(SYSDRV_DIR)/mk/targets.mk
include $(SYSDRV_DIR)/mk/prepare.mk
include $(SYSDRV_DIR)/mk/uboot.mk
include $(SYSDRV_DIR)/mk/kernel.mk
include $(SYSDRV_DIR)/mk/buildroot.mk
include $(SYSDRV_DIR)/mk/tools.mk
include $(SYSDRV_DIR)/mk/drv.mk
include $(SYSDRV_DIR)/mk/rootfs.mk
include $(SYSDRV_DIR)/mk/env.mk
include $(SYSDRV_DIR)/mk/clean.mk
