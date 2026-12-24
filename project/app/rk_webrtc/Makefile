ifeq ($(APP_PARAM),)
APP_PARAM := ../Makefile.param
include $(APP_PARAM)
endif

export LC_ALL=C
SHELL := /bin/bash

CURRENT_DIR := $(shell pwd)
PKG_NAME := rk_webrtc
PKG_BIN ?= out
PKG_BUILD ?= build
GO ?= go
RELEASE_BIN := $(PKG_BIN)/bin/rk_webrtc

.PHONY: all clean distclean info

all: $(RELEASE_BIN)
	@echo "build $(PKG_NAME) done"
	$(call MAROC_COPY_PKG_TO_APP_OUTPUT, $(RK_APP_OUTPUT), $(PKG_BIN))

$(RELEASE_BIN): main.go index.html go.mod go.sum
	@command -v "$(GO)" >/dev/null 2>&1 || { \
		echo "Go toolchain not found: $(GO)"; \
		echo "Install Go >= 1.24 or pass GO=/path/to/go"; \
		exit 1; }
	@mkdir -p $(dir $@)
	CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7 \
		$(GO) build -trimpath -ldflags='-s -w' -o $@ .

info:
	@echo "GO: $(GO)"
	@echo "RK_APP_OUTPUT: $(RK_APP_OUTPUT)"
	@echo "Go toolchain: $(shell $(GO) version 2>/dev/null || echo 'not found')"

clean:
	rm -rf $(PKG_BIN) $(PKG_BUILD)

distclean: clean
