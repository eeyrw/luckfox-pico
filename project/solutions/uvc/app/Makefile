
ifeq ($(APP_PARAM), )
    APP_PARAM:=../../../app/Makefile.param
    include $(APP_PARAM)
endif

export LC_ALL=C
SHELL:=/bin/bash

CURRENT_DIR := $(shell pwd)

PKG_NAME := uvc_app
PKG_BIN ?= out
PKG_BUILD ?= build

LCD_PREVIEW_SRC := rk_lcd_preview/rk_lcd_preview.c
LCD_PREVIEW_BIN := $(RK_APP_OUTPUT)/bin/rk_lcd_preview
LCD_GRAY_ONCE_SRC := rk_lcd_preview/rk_lcd_gray_once.c
LCD_GRAY_ONCE_BIN := $(RK_APP_OUTPUT)/bin/rk_lcd_gray_once
LCD_PATTERN_SRC := rk_lcd_preview/rk_lcd_pattern.c
LCD_PATTERN_BIN := $(RK_APP_OUTPUT)/bin/rk_lcd_pattern

# debug: build cmake with more message
# PKG_CONF_OPTS += -DCMAKE_VERBOSE_MAKEFILE=ON
#
RK_UVC_APP_CONFIG :=

ifeq ($(RK_ENABLE_FASTBOOT),y)
PKG_CONF_OPTS += -DRK_ENABLE_FASTBOOT=ON
RK_APP_OPTS += -DRK_ENABLE_FASTBOOT
endif

ifeq ($(RK_APP_CHIP), rv1106)
ifneq (, $(filter UVC_TINY, $(RK_APP_TYPE)))
	RK_UVC_APP_CONFIG := -DCOMPILE_FOR_MPI=ON
else
$(info ### disable make uvc demo)
endif
else 
$(info ### unknow RK_APP_CHIP)
endif

RK_APP_CFLAGS = -I $(RK_APP_MEDIA_INCLUDE_PATH) \
				-I $(RK_APP_MEDIA_INCLUDE_PATH)/libdrm \
				-I $(RK_APP_MEDIA_INCLUDE_PATH)/rkaiq \
				-I $(RK_APP_MEDIA_INCLUDE_PATH)/rkaiq/uAPI \
				-I $(RK_APP_MEDIA_INCLUDE_PATH)/rkaiq/uAPI2 \
				-I $(RK_APP_MEDIA_INCLUDE_PATH)/rkaiq/algos \
				-I $(RK_APP_MEDIA_INCLUDE_PATH)/rkaiq/common \
				-I $(RK_APP_MEDIA_INCLUDE_PATH)/rkaiq/xcore \
				-I $(RK_APP_MEDIA_INCLUDE_PATH)/rkaiq/iq_parser \
				-I $(RK_APP_MEDIA_INCLUDE_PATH)/rkaiq/iq_parser_v2 \
				-I $(RK_APP_MEDIA_INCLUDE_PATH)/easymedia
RK_APP_LDFLAGS = -L $(RK_APP_MEDIA_LIBS_PATH)

RK_APP_OPTS += -Wl,-rpath-link,$(RK_APP_MEDIA_LIBS_PATH):$(RK_APP_PATH_LIB_INCLUDE)/root/usr/lib
PKG_CONF_OPTS += -DCMAKE_C_FLAGS="$(RK_APP_CFLAGS) $(RK_APP_LDFLAGS) $(RK_APP_OPTS)" \
				-DCMAKE_CXX_FLAGS="$(RK_APP_CFLAGS) $(RK_APP_LDFLAGS) $(RK_APP_OPTS)" \
				-DRK_APP_MEDIA_DIR="$(RK_APP_PATH_LIB_INCLUDE)"

PKG_CONF_OPTS += -DUVC_APP_CROSS_COMPILE="$(RK_APP_CROSS)"

# define project/cfg/BoardConfig*.mk
ifneq ($(RK_UVC_APP_CONFIG),)
PKG_TARGET := uvc_app-build
$(info ** $(PKG_NAME) build $(RK_APP_TYPE) **)
endif

ifeq ($(PKG_BIN),)
$(error ### $(CURRENT_DIR): PKG_BIN is NULL, Please Check !!!)
endif

.PHONY: all clean distclean

all: $(PKG_TARGET) lcd_preview
	@echo "build $(PKG_NAME) done"

.PHONY: lcd_preview

lcd_preview:
	@mkdir -p $(dir $(LCD_PREVIEW_BIN))
	$(RK_APP_CROSS)-gcc $(RK_APP_CROSS_CFLAGS) \
		-D_LARGEFILE_SOURCE -D_LARGEFILE64_SOURCE -D_FILE_OFFSET_BITS=64 \
		-O2 -Wall -Wextra -std=gnu11 \
		-o $(LCD_PREVIEW_BIN) $(LCD_PREVIEW_SRC)
	$(RK_APP_CROSS)-gcc $(RK_APP_CROSS_CFLAGS) \
		-D_LARGEFILE_SOURCE -D_LARGEFILE64_SOURCE -D_FILE_OFFSET_BITS=64 \
		-O2 -Wall -Wextra -std=gnu11 \
		-o $(LCD_GRAY_ONCE_BIN) $(LCD_GRAY_ONCE_SRC)
	$(RK_APP_CROSS)-gcc $(RK_APP_CROSS_CFLAGS) \
		-D_LARGEFILE_SOURCE -D_LARGEFILE64_SOURCE -D_FILE_OFFSET_BITS=64 \
		-O2 -Wall -Wextra -std=gnu11 \
		-o $(LCD_PATTERN_BIN) $(LCD_PATTERN_SRC)

uvc_app-build:
	@echo "RK_APP_CHIP is $(RK_APP_CHIP)"
	@echo "RK_APP_TYPE is $(RK_APP_TYPE)"
	rm -rf $(PKG_BIN) $(PKG_BUILD); \
	mkdir -p $(PKG_BIN);
	mkdir -p $(PKG_BUILD);
	pushd $(PKG_BUILD)/; \
		rm -rf CMakeCache.txt; \
		cmake $(CURRENT_DIR)/$(PKG_NAME)/ \
			-DCMAKE_C_COMPILER=$(RK_APP_CROSS)-gcc \
			-DCMAKE_CXX_COMPILER=$(RK_APP_CROSS)-g++ \
			-DCMAKE_INSTALL_PREFIX="$(CURRENT_DIR)/$(PKG_BIN)" \
			-DCMAKE_BUILD_TYPE=Release \
			-DCMAKE_COLOR_MAKEFILE=OFF \
			-DCMAKE_SYSTEM_NAME=Linux \
			$(RK_UVC_APP_CONFIG) \
			$(PKG_CONF_OPTS) ;\
			make -j$(RK_APP_JOBS) || exit -1; \
			make install; \
	popd;
	$(call MAROC_COPY_PKG_TO_APP_OUTPUT, $(RK_APP_OUTPUT), $(PKG_BIN))

clean:
	@rm -rf $(PKG_BIN) $(PKG_BUILD) $(LCD_PREVIEW_BIN) $(LCD_GRAY_ONCE_BIN) $(LCD_PATTERN_BIN)

distclean: clean

info:
ifneq ($(RK_UVC_APP_CONFIG),)
	@echo -e "$(C_YELLOW)-------------------------------------------------------------------------$(C_NORMAL)"
	@echo -e "RK_APP_TYPE=$(RK_APP_TYPE)"
	@echo -e "option support as follow:"
	@echo -e "	UVC"
	@echo -e "$(C_YELLOW)-------------------------------------------------------------------------$(C_NORMAL)"
endif
