ifeq ($(APP_PARAM),)
APP_PARAM := ../Makefile.param
include $(APP_PARAM)
endif

export LC_ALL=C
SHELL := /bin/bash

CURRENT_DIR := $(shell pwd)
PKG_NAME := rve_demo
PKG_BIN ?= out
PKG_BUILD ?= build

CC := $(RK_APP_CROSS)-gcc
CFLAGS := -O2 -g -Wall -Wextra $(RK_APP_CROSS_CFLAGS) \
	-I$(RK_APP_MEDIA_INCLUDE_PATH)
LDFLAGS := -L$(RK_APP_MEDIA_LIBS_PATH) \
	-Wl,-rpath-link,$(RK_APP_MEDIA_LIBS_PATH):$(RK_APP_PATH_LIB_INCLUDE)/root/usr/lib \
	-Wl,-rpath,/oem/usr/lib:/oem/lib -lrockit -lrve -lm
RELEASE_BIN := $(PKG_BIN)/bin/rve_demo

.PHONY: all clean distclean info

all: $(RELEASE_BIN)
	$(call MAROC_COPY_PKG_TO_APP_OUTPUT, $(RK_APP_OUTPUT), $(PKG_BIN))

$(RELEASE_BIN): rve_demo.c
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS)

info:
	@echo "CC: $(CC)"
	@echo "media include: $(RK_APP_MEDIA_INCLUDE_PATH)"
	@echo "media lib: $(RK_APP_MEDIA_LIBS_PATH)"

clean:
	rm -rf $(PKG_BIN) $(PKG_BUILD)

distclean: clean
