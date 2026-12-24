export LC_ALL=C
SHELL := /bin/bash

CURRENT_DIR := $(shell pwd)
PKG_NAME := rk_webrtc
GO ?= go
ifneq ($(strip $(RK_APP_OUTPUT)),)
PKG_BIN := $(RK_APP_OUTPUT)
else
PKG_BIN ?= out
endif
RELEASE_BIN := $(PKG_BIN)/bin/rk_webrtc

.PHONY: all clean distclean info

all: $(RELEASE_BIN)
	@echo "build $(PKG_NAME) done"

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
	@echo "Go toolchain: $(shell $(GO) version 2>/dev/null || echo 'not found')"
	@echo "PKG_BIN: $(PKG_BIN)"

clean:
	rm -rf out build

distclean: clean
