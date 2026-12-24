# Shared GNU Make definitions for sysdrv/media/app sub-projects.

C_BLACK  = \e[30;1m
C_RED    = \e[31;1m
C_GREEN  = \e[32;1m
C_YELLOW = \e[33;1m
C_BLUE   = \e[34;1m
C_PURPLE = \e[35;1m
C_CYAN   = \e[36;1m
C_WHITE  = \e[37;1m
C_NORMAL = \033[0m

# Canonical job count: build.sh exports RK_JOBS, direct make derives it from
# the host CPU count once here so every sub-project sees the same value.
# Shared loader for SDK component versions (also sourced by project/build.sh).
PROJECT_MK_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
include $(PROJECT_MK_DIR)/versions.mk
include $(PROJECT_MK_DIR)/macros.mk

# Supported hardware/storage tokens shared by sysdrv/media/app makefront-ends.
PROJECT_SUPPORTED_CHIPS := rv1126 rk3588 rv1106
PROJECT_SUPPORTED_BOOT_MEDIA := emmc sd_card spi_nor spi_nand slc_nand

# Derive the canonical CPU-count-minus-one fallback for empty or historical
# externally supplied "0" values.
ifeq ($(filter-out 0,$(RK_JOBS)),)
RK_JOBS := $(shell n=$$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1); if [ "$$n" -gt 1 ]; then echo $$((n - 1)); else echo 1; fi)
endif
export RK_JOBS

# Lightweight jobserver propagation helper for shell-level recursive make
# recipes.  When this make already has a GNU Make jobserver (for example
# under build.sh's top-level -j), recursive invocations must not add -jN
# again.  Standalone direct make invocations without a jobserver retain the
# historical parallel build by passing -j$(RK_JOBS) once.
RK_MAKE_JOBSERVER := $(findstring --jobserver-auth=,$(MAKEFLAGS))\
	$(findstring --jobserver-fds=,$(MAKEFLAGS))\
	$(filter -j% --jobs%,$(MAKEFLAGS))
ifeq ($(strip $(RK_MAKE_JOBSERVER)),)
RK_MAKE_JOBS_FLAG := -j$(RK_JOBS)
else
RK_MAKE_JOBS_FLAG :=
endif
