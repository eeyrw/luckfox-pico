ifeq ($(SYSDRV_PARAM), )
    SYSDRV_PARAM:=../Makefile.param
    include $(SYSDRV_PARAM)
endif

export LC_ALL=C
SHELL:=/bin/bash

CURRENT_DIR := $(shell pwd)
PKG_BIN := out

M_OUT_DIR := $(CURRENT_DIR)/$(PKG_BIN)
export M_OUT_DIR
M_DIRS := rockit kmpp wifi motor
################################################################################
##  build target
################################################################################
.PHONY: all clean distclean $(M_DIRS) $(M_OUT_DIR)

all: $(M_DIRS) | $(M_OUT_DIR)
	@cp insmod_ko.sh $(CURRENT_DIR)/$(PKG_BIN);
	$(call MAROC_COPY_PKG_TO_SYSDRV_OUTPUT, $(KERNEL_DRV_KO_INSTALL_PATH), $(CURRENT_DIR)/$(PKG_BIN))

$(M_OUT_DIR):
	@mkdir -p $@

$(M_DIRS): | $(M_OUT_DIR)
	@test ! -f $@/Makefile || $(MAKE) $(RK_MAKE_JOBS_FLAG) -C $@

distclean: clean

clean:
	@set -e; for target in $(M_DIRS); do test ! -f $$target/Makefile || $(MAKE) -C $$target clean; done
	@rm -rf $(PKG_BIN)
