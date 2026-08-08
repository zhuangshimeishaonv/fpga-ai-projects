CROSS_COMPILE ?= arm-linux-gnueabihf-
CC := $(CROSS_COMPILE)gcc
CPPFLAGS += -I../include/uapi -I../../include
CFLAGS ?= -O2 -g
CFLAGS += -std=gnu89 -Wall -Wextra -Werror

.PHONY: all clean

all: doomgpu-smoke

doomgpu-smoke: doomgpu_smoke.c ../include/uapi/linux/doomgpu.h \
		../../include/doomgpu_abi.h
	$(CC) $(CPPFLAGS) $(CFLAGS) $(LDFLAGS) -o $@ doomgpu_smoke.c $(LDLIBS)

clean:
	$(RM) doomgpu-smoke
