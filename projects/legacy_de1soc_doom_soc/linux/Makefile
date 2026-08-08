ifneq ($(KERNELRELEASE),)

ccflags-y += -marm -march=armv7-a
ccflags-y += -I$(src)/include/uapi -I$(src)/../include
obj-m += doomgpu.o
doomgpu-objs := driver/doomgpu_drv.o

else

ARCH ?= arm
CROSS_COMPILE ?= arm-linux-gnueabihf-
KDIR ?= /path/to/linux-3.12

.PHONY: all module userspace clean

all: module userspace

module:
	$(MAKE) -C $(KDIR) M=$(CURDIR) ARCH=$(ARCH) \
		CROSS_COMPILE=$(CROSS_COMPILE) modules

userspace:
	$(MAKE) -C userspace CROSS_COMPILE=$(CROSS_COMPILE)

clean:
	$(MAKE) -C $(KDIR) M=$(CURDIR) ARCH=$(ARCH) \
		CROSS_COMPILE=$(CROSS_COMPILE) clean
	$(MAKE) -C userspace clean

endif
