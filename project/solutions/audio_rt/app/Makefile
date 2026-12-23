ifeq ($(APP_PARAM),)
APP_PARAM := ../../../app/Makefile.param
include $(APP_PARAM)
endif

export LC_ALL=C
SHELL := /bin/bash

CURRENT_DIR := $(shell pwd)
PKG_NAME := fluidsynth_rt
PKG_BIN ?= out
PKG_BUILD ?= build

# Board Buildroot sysroot supplies glib-2.0/gthread-2.0 and alsa-lib.
# vendor/third_party/fluidsynth is built as a static library so only the app
# binary needs to be deployed; the general purpose libraries stay in rootfs.
BR_OUTPUT := $(firstword $(wildcard $(BUILDROOT_DIR)/buildroot-*/output))
BR_STAGING := $(firstword $(wildcard $(BR_OUTPUT)/staging))
ifeq ($(wildcard $(BR_STAGING)/usr/lib/pkgconfig/glib-2.0.pc),)
BR_STAGING := $(firstword $(wildcard $(BR_OUTPUT)/host/*/sysroot))
endif
BR_HOST_BIN := $(BR_OUTPUT)/host/bin
BR_TOOLCHAIN_FILE ?= $(BR_OUTPUT)/host/share/buildroot/toolchainfile.cmake
BR_PKG_CONFIG ?= $(BR_HOST_BIN)/pkg-config
BR_CMAKE ?= $(BR_HOST_BIN)/cmake
BR_NINJA ?= $(BR_HOST_BIN)/ninja

ifeq ($(wildcard $(BR_STAGING)/usr/lib/pkgconfig/glib-2.0.pc),)
$(error Buildroot sysroot is missing glib-2.0; enable BR2_PACKAGE_LIBGLIB2 and rebuild rootfs)
endif

PATH := $(BR_HOST_BIN):$(PATH)
CXX := $(RK_APP_CROSS)-g++
READELF := $(RK_APP_CROSS)-readelf

PKG_ENV := PKG_CONFIG_LIBDIR=$(BR_STAGING)/usr/lib/pkgconfig:$(BR_STAGING)/usr/share/pkgconfig \
           PKG_CONFIG_SYSROOT_DIR=$(BR_STAGING)
PKG_CFLAGS := $(shell $(PKG_ENV) $(BR_PKG_CONFIG) --cflags glib-2.0 gthread-2.0 alsa)
PKG_LIBS := $(shell $(PKG_ENV) $(BR_PKG_CONFIG) --libs glib-2.0 gthread-2.0 alsa)

FLUID_SRC := third_party/fluidsynth
FLUID_BUILD := $(PKG_BUILD)/fluidsynth
FLUID_LIB := $(FLUID_BUILD)/src/libfluidsynth.a
RELEASE_BIN := $(PKG_BIN)/bin/fluidsynth_rt

# Same Cortex-A7/NEON optimization as the RPi2 build:
# float internal DSP + O3/unsafe-math/openmp-simd for vectorization.
FLUID_BASE_DEFS := -D_LARGEFILE_SOURCE -D_LARGEFILE64_SOURCE -D_FILE_OFFSET_BITS=64 -D_FORTIFY_SOURCE=1
FLUID_OPT_FLAGS := -march=armv7-a -mfpu=neon -mfloat-abi=hard -O3 -funroll-loops \
	-fno-math-errno -funsafe-math-optimizations -fno-signed-zeros \
	-fno-trapping-math -fopenmp-simd
FLUID_CMAKE_OPTS := \
	-G Ninja \
	-DCMAKE_TOOLCHAIN_FILE=$(BR_TOOLCHAIN_FILE) \
	-DCMAKE_MAKE_PROGRAM=$(BR_NINJA) \
	-DPKG_CONFIG_EXECUTABLE=$(BR_PKG_CONFIG) \
	-DCMAKE_BUILD_TYPE=Release \
	-DCMAKE_POSITION_INDEPENDENT_CODE=OFF \
	"-DCMAKE_C_FLAGS=$(FLUID_BASE_DEFS) $(FLUID_OPT_FLAGS) -g0" \
	"-DCMAKE_CXX_FLAGS=$(FLUID_BASE_DEFS) $(FLUID_OPT_FLAGS) -g0" \
	-Denable-floats=ON \
	-DBUILD_SHARED_LIBS=OFF \
	-Denable-alsa=OFF \
	-Denable-aufile=OFF \
	-Denable-dbus=OFF \
	-Denable-ipv6=OFF \
	-Denable-network=OFF \
	-Denable-jack=OFF \
	-Denable-ladspa=OFF \
	-Denable-libinstpatch=OFF \
	-Denable-libsndfile=OFF \
	-Denable-midishare=OFF \
	-Denable-oss=OFF \
	-Denable-portaudio=OFF \
	-Denable-pulseaudio=OFF \
	-Denable-pipewire=OFF \
	-Denable-readline=OFF \
	-Denable-sdl2=OFF \
	-Denable-sdl3=OFF \
	-Denable-systemd=OFF \
	-Denable-openmp=OFF \
	-Denable-fpe-check=OFF \
	-Denable-ubsan=OFF \
	-Denable-trap-on-fpe=OFF \
	-Denable-coverage=OFF \
	-Denable-profiling=OFF

CXXFLAGS := -std=c++17 -O2 -g -Wall -Wextra \
	$(RK_APP_CROSS_CFLAGS) $(FLUID_BASE_DEFS) \
	$(PKG_CFLAGS) -I$(FLUID_BUILD)/include -I$(FLUID_SRC)/include
LIBS := $(FLUID_LIB) $(PKG_LIBS) -lpthread -ldl -lm

.PHONY: all check clean distclean info

all: $(RELEASE_BIN)
	$(call MAROC_COPY_PKG_TO_APP_OUTPUT, $(RK_APP_OUTPUT), $(PKG_BIN))

FLUID_SRC_FILES := $(shell find $(FLUID_SRC)/CMakeLists.txt $(FLUID_SRC)/cmake_admin \
	$(FLUID_SRC)/include $(FLUID_SRC)/src -type f 2>/dev/null)

$(FLUID_LIB): $(FLUID_SRC_FILES)
	@mkdir -p $(FLUID_BUILD)
	$(PKG_ENV) $(BR_CMAKE) -S $(FLUID_SRC) -B $(FLUID_BUILD) $(FLUID_CMAKE_OPTS)
	$(BR_CMAKE) --build $(FLUID_BUILD) --target libfluidsynth

$(RELEASE_BIN): src/main.cpp $(FLUID_LIB)
	@mkdir -p $(dir $@)
	$(CXX) $(CXXFLAGS) -o $@ src/main.cpp $(LIBS)

info:
	@echo "CXX: $(CXX)"
	@$(CXX) --version | head -n 1
	@echo "BR_STAGING: $(BR_STAGING)"
	@echo "PKG_CFLAGS: $(PKG_CFLAGS)"
	@echo "PKG_LIBS: $(PKG_LIBS)"
	@echo "FLUID_SRC: $(FLUID_SRC)"
	@ls -lh $(FLUID_LIB) 2>/dev/null || true

check: $(RELEASE_BIN)
	@$(READELF) -h $(RELEASE_BIN) | grep -q 'Machine:.*ARM' || { echo "not an ARM ELF!"; exit 1; }
	@$(READELF) -d $(RELEASE_BIN) | grep -q 'libasound' || { echo "libasound not linked!"; exit 1; }
	@$(READELF) -d $(RELEASE_BIN) | grep -q 'libglib-2.0' || { echo "libglib-2.0 not linked!"; exit 1; }
	@$(READELF) -d $(RELEASE_BIN) | grep -q 'libfluidsynth' && { echo "libfluidsynth should be static!"; exit 1; } || true
	@echo "ELF check OK: ARMv7 + static libfluidsynth + ALSA + GLib"

clean:
	rm -rf $(PKG_BIN) $(PKG_BUILD)

distclean: clean
