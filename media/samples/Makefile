
ifeq ($(MEDIA_PARAM), )
    MEDIA_PARAM:=../Makefile.param
    include $(MEDIA_PARAM)
endif

ifneq ($(findstring $(RK_ENABLE_SAMPLE),n y),)
CONFIG_RK_SAMPLE=$(RK_ENABLE_SAMPLE)
else
CONFIG_RK_SAMPLE=y
endif

CURRENT_DIR := $(shell pwd)

ifeq ($(rk_static),1)
export BUILD_STATIC_LINK=y
else
export BUILD_STATIC_LINK=n
endif

ifeq ($(RK_MEDIA_SAMPLE_STATIC_LINK),y)
export BUILD_STATIC_LINK=y
else
export BUILD_STATIC_LINK=n
endif

PKG_NAME := sample
PKG_BUILD ?= build

all: $(PKG_TARGET)
ifeq ($(CONFIG_RK_SAMPLE),y)
ifneq ($(strip $(RK_MEDIA_STAGING_DIR)),)
	@$(MAKE) $(RK_MAKE_JOBS_FLAG) -C $(CURRENT_DIR)/simple_test/
	@$(MAKE) $(RK_MAKE_JOBS_FLAG) -C $(CURRENT_DIR)/example/
else
	@echo "Skip $(PKG_NAME): Buildroot staging sysroot not found (run ./build.sh rootfs first)"
endif
endif
	@echo "build $(PKG_NAME) done";

example-build:

simple_test-build:

clean:
	@$(MAKE) -C $(CURRENT_DIR)/example/ clean
	@$(MAKE) -C $(CURRENT_DIR)/simple_test/ clean

help:
	@echo "help message:"
	@echo "     build with dynamic link:  make "
	@echo "     build with static  link:  make rk_static=1"

distclean: clean
