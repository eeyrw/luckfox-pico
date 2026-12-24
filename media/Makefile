
MAKEFILE_DIR := $(shell dirname $(realpath $(lastword $(MAKEFILE_LIST))))
export LC_ALL=C
SHELL:=/bin/bash
AT?=@

################################################################################
##   Input Configuraton Overlay
################################################################################
ifneq ($(RK_TOOLCHAIN_CROSS),)
RK_MEDIA_CROSS:= $(RK_TOOLCHAIN_CROSS)
endif

################################################################################
##   Public Configuraton
################################################################################
include $(MAKEFILE_DIR)/Makefile.param

media_src := $(wildcard ./*/Makefile)
media_src := $(patsubst ./%/Makefile,%,$(media_src))
media_src := $(filter-out samples,$(media_src))

# Explicit dependencies between media components.  All other components are
# independent and may be built in parallel under a shared GNU Make jobserver.
media_deps_rockit := mpp rga common_algorithm
media_deps_isp := rga
media_deps_ive := rockit
media_deps_luckfox := rockit isp
################################################################################
##  build target
################################################################################
.PHONY: all media_libs media_output_prepare clean distclean $(media_src)

all: media_libs
	$(MAKE) $(RK_MAKE_JOBS_FLAG) -C ./samples
ifneq ($(strip $(RK_PROJECT_PATH_MEDIA)),$(strip $(RK_MEDIA_OUTPUT)))
	$(call MAROC_COPY_PKG_TO_MEDIA_OUTPUT, $(RK_PROJECT_PATH_MEDIA), $(RK_MEDIA_OUTPUT))
endif

media_libs: media_output_prepare $(media_src)

media_output_prepare:
	@rm -rf "$(RK_MEDIA_OUTPUT)"

$(media_src): media_output_prepare
	$(MAKE) $(RK_MAKE_JOBS_FLAG) -C $@

$(foreach target,$(media_src),$(eval $(target): $(media_deps_$(target))))

distclean: clean

clean:
	@set -e; for target in $(media_src); do $(MAKE) -C $$target distclean; done
	@$(MAKE) -C ./samples distclean
	@rm -rf $(RK_MEDIA_OUTPUT)

info:
	@echo -e "$(C_YELLOW)-------------------------------------------------------------------------$(C_NORMAL)"
	@echo -e "$(C_YELLOW)$(RK_MEDIA_CHIP) media info:"
	@env|grep "^CONFIG\|^RK_MEDIA" | grep -v "CONFIG_RK_MEDIA_CROSS\|CONFIG_RK_CHIP" | sort
	@echo -e "$(C_YELLOW)-------------------------------------------------------------------------$(C_NORMAL)"

strip:
	$(call MAROC_STRIP_DEBUG_SYMBOL, $(RK_MEDIA_OUTPUT))
