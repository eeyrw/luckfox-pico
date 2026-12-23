ifeq ($(SYSDRV_PARAM), )
    SYSDRV_PARAM:=../../Makefile.param
    include $(SYSDRV_PARAM)
endif

ifneq ($(SYSDRV_KERNEL_OBJS_OUTPUT_DIR),)
WIFI_BUILD_KERNEL_OBJ_DIR=$(SYSDRV_KERNEL_OBJS_OUTPUT_DIR)
else
WIFI_BUILD_KERNEL_OBJ_DIR=$(KERNEL_DIR)
endif

WIFI_USB_TARGETS :=
WIFI_SDIO_TARGETS :=

ifeq ($(ENABLE_WIFI),y)

WIFI_USB = $(shell grep -o "CONFIG_USB=y" $(WIFI_BUILD_KERNEL_OBJ_DIR)/.config)
WIFI_SDIO = $(shell grep -o "CONFIG_MMC=y" $(WIFI_BUILD_KERNEL_OBJ_DIR)/.config)
WIFI_RFKILL = $(shell grep -o "CONFIG_RFKILL=y" $(WIFI_BUILD_KERNEL_OBJ_DIR)/.config)
export WIFI_RFKILL WIFI_BUILD_KERNEL_OBJ_DIR

ifneq ($(RK_ENABLE_WIFI_CHIP),)

ifneq ($(findstring $(RK_ENABLE_WIFI_CHIP),"RTL8188FTV"),)
WIFI_USB_TARGETS += rtl8188ftv
endif
ifneq ($(findstring $(RK_ENABLE_WIFI_CHIP),"SSV6X5X"),)
WIFI_USB_TARGETS += ssv6x5x
endif
ifneq ($(findstring $(RK_ENABLE_WIFI_CHIP),"SSV6115"),)
WIFI_USB_TARGETS += ssv6115
endif
ifneq ($(findstring $(RK_ENABLE_WIFI_CHIP),"AIC8800DW_USB"),)
WIFI_USB_TARGETS += aic8800_usb
endif
ifneq ($(findstring $(RK_ENABLE_WIFI_CHIP),"AIC8800MC"),)
WIFI_USB_TARGETS += aic8800_netdrv
endif
ifneq ($(findstring $(RK_ENABLE_WIFI_CHIP),"RTL8189FS"),)
WIFI_SDIO_TARGETS += rtl8189fs
endif
ifneq ($(findstring $(RK_ENABLE_WIFI_CHIP),"HI3861L"),)
WIFI_SDIO_TARGETS += hichannel
endif
ifneq ($(findstring $(RK_ENABLE_WIFI_CHIP),"ATBM603X"),)
WIFI_SDIO_TARGETS += atbm
endif
ifneq ($(findstring $(RK_ENABLE_WIFI_CHIP),"ATBM6441"),)
WIFI_SDIO_TARGETS += atbm6441
endif
ifneq ($(findstring $(RK_ENABLE_WIFI_CHIP),"AIC8800DC"),)
WIFI_SDIO_TARGETS += aic8800dc
endif
ifneq ($(WIFI_RFKILL),)
ifneq ($(findstring $(RK_ENABLE_WIFI_CHIP),"AP6XXX"),)
WIFI_SDIO_TARGETS += bcmdhd
endif
endif

else

WIFI_USB_TARGETS := rtl8188ftv ssv6x5x ssv6115 aic8800_usb
WIFI_SDIO_TARGETS := rtl8189fs hichannel atbm atbm6441 aic8800dc
ifneq ($(WIFI_RFKILL),)
WIFI_SDIO_TARGETS += bcmdhd
endif
WIFI_SDIO_TARGETS += aic8800_netdrv

endif

ifneq ($(WIFI_USB),)
PKG_TARGET := build-usb
PKG_CLEAN_TARGET += build-usb-clean
else
WIFI_USB_TARGETS :=
endif

ifneq ($(WIFI_SDIO),)
PKG_TARGET += build-sdio
PKG_CLEAN_TARGET += build-sdio-clean
else
WIFI_SDIO_TARGETS :=
endif

endif

ifeq ($(M_OUT_DIR),)
# TODO
$(error Please build on upper directory)
endif

.PHONY: all clean build-usb build-sdio build-usb-clean build-sdio-clean \
    $(WIFI_USB_TARGETS) $(WIFI_SDIO_TARGETS)

all: $(PKG_TARGET)
	@echo "build wifi done"
	@echo "build wifi $(WIFI_RFKILL)"
ifeq ($(ENABLE_WIFI),y)
	@cp insmod_wifi.sh $(M_OUT_DIR);
endif

build-usb: $(WIFI_USB_TARGETS)
build-sdio: $(WIFI_SDIO_TARGETS)

$(sort $(WIFI_USB_TARGETS) $(WIFI_SDIO_TARGETS)):
	@$(MAKE) $(RK_MAKE_JOBS_FLAG) -C $@

build-sdio-clean:
	@$(MAKE) -C rtl8189fs clean
	@$(MAKE) -C bcmdhd clean
	@$(MAKE) -C hichannel clean
	@$(MAKE) -C atbm clean
	@$(MAKE) -C atbm6441 clean
	@$(MAKE) -C aic8800_netdrv clean

build-usb-clean:
	@$(MAKE) -C rtl8188ftv clean
	@$(MAKE) -C ssv6x5x clean
	@$(MAKE) -C ssv6115 clean
	@$(MAKE) -C aic8800_usb clean

clean: $(PKG_CLEAN_TARGET)
