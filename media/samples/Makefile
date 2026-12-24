
ifeq ($(MEDIA_PARAM), )
    MEDIA_PARAM:=../Makefile.param
    include $(MEDIA_PARAM)
endif

ifeq ($(RK_ENABLE_SAMPLE),n)
CONFIG_RK_SAMPLE=n
else
CONFIG_RK_SAMPLE=y
endif

CURRENT_DIR := $(shell pwd)

BUILD_STATIC_LINK=n
ifeq ($(rk_static),1)
BUILD_STATIC_LINK=y
endif
ifeq ($(RK_MEDIA_SAMPLE_STATIC_LINK),y)
BUILD_STATIC_LINK=y
endif
export BUILD_STATIC_LINK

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
