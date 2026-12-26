# Minimal hardcoded custom bootloader sample.
#
# Build:
#   make
# Output:
#   uboot.img  (256 KiB, write to the board's "uboot" MTD partition)

ROOT_DIR := $(abspath $(CURDIR)/../..)
BOARD ?= pro-max-nand-uvc
CROSS_COMPILE ?= $(ROOT_DIR)/tools/linux/toolchain/arm-rockchip830-linux-uclibcgnueabihf/bin/arm-rockchip830-linux-uclibcgnueabihf-
MKIMAGE ?= $(ROOT_DIR)/output/boards/$(BOARD)/build/work/uboot/u-boot/tools/mkimage

CC := $(CROSS_COMPILE)gcc
LD := $(CROSS_COMPILE)ld
OBJCOPY := $(CROSS_COMPILE)objcopy
DTC ?= dtc

CFLAGS := -marm -march=armv7-a -mno-unaligned-access -O2 -g \
	  -ffreestanding -fno-builtin -fno-pic -fno-pie -fno-stack-protector \
	  -fno-asynchronous-unwind-tables -fno-unwind-tables -fno-common \
	  -Wall -Wextra
LDFLAGS := -T link.ld -nostdlib --build-id=none

OBJS := start.o main.o uart.o

all: uboot.img

start.o: start.S
	$(CC) $(CFLAGS) -c -o $@ $<

main.o: main.c uart.h
	$(CC) $(CFLAGS) -c -o $@ $<

uart.o: uart.c uart.h
	$(CC) $(CFLAGS) -c -o $@ $<

custom-boot.elf: $(OBJS) link.ld
	$(LD) $(LDFLAGS) -o $@ $(OBJS)

custom-boot.bin: custom-boot.elf
	$(OBJCOPY) -O binary $< $@

fdt.dtb: fdt.dts
	$(DTC) -I dts -O dtb -o $@ $<

uboot.itb: boot.its custom-boot.bin fdt.dtb
	$(MKIMAGE) -f boot.its $@

# The uboot MTD partition is 512 KiB; the vendor image is padded to 256 KiB.
uboot.img: uboot.itb
	cp $< $@
	truncate -s 262144 $@

clean:
	rm -f $(OBJS) custom-boot.elf custom-boot.bin fdt.dtb uboot.itb uboot.img

.PHONY: all clean
