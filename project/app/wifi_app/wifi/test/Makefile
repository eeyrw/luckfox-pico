CFLAGS := -Wall -g
CC := $(RK_APP_CROSS)-gcc
WIFI_APP_PKG_BIN ?= $(abspath ../../out)

all: rkwifi_server

OBJS += \
	rkwifi_cli.o \
	main.o \
	rk_wifi_test.o \
	softap/softap.o

ARCH=arm
CFLAGS += -I ../include/ -I ./ -fpic -rdynamic
#CFLAGS += -Wno-declaration-after-statement -funsigned-char -freg-struct-return -fno-strict-aliasing -Wtrampolines -Wformat=2 -Wshadow -Wall -fpic -fpie -fno-common -Wfloat-equal -Wextra -fvisibility=hidden
#CFLAGS += -D_FORTIFY_SOURCE=2 -O2 -pipe
#LDFLAGS += -Wl,-z,relro,-z,now -Wl,-z,noexecstack -pie -Wl,-Bsymbolic -rdynamic -Wl,--no-undefined -fpic
ifeq ($(RK_ENABLE_FASTBOOT),y)
LDFLAGS += -lpthread -lrkwifibt -L $(WIFI_APP_PKG_BIN)/lib/
else
LDFLAGS += -lpthread -lrkwifibt -lwpa_client -L $(WIFI_APP_PKG_BIN)/lib/
endif

rkwifi_server: $(OBJS)
	$(info "$(PWD)")
	@mkdir -p $(WIFI_APP_PKG_BIN)/bin
	$(CC) -o $(WIFI_APP_PKG_BIN)/bin/rkwifi_server $(OBJS) $(LDFLAGS)

%.o: %.c
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -f $(OBJS) rkwifi_server
