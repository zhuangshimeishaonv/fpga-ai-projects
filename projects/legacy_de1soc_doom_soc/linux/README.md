# DoomGPU Linux integration

This directory is the minimal Linux-side integration for the DE1-SoC
DoomGPU. It targets the board's existing vendor Linux 3.12 baseline while
keeping the UAPI usable on newer kernels.

The driver owns one 32 MiB `dma_alloc_coherent()` arena. The first 256 KiB is
an unmapped guard; userspace can map only the remaining data area. Every
submitted 64-byte command is copied once, validated against the frozen RTL ABI
and written by the driver to the backpressured direct-command CSR. Userspace
cannot program a DMA base, map the CSR page, or alter a command after
validation. The misc device is created mode `0600`, and the driver permits one
open file at a time.

## Files

- `driver/doomgpu_drv.c`: OF platform driver, IRQ handler, coherent arena,
  validated direct-CSR submit/wait/palette UAPI and restricted data `mmap`.
- `include/uapi/linux/doomgpu.h`: fixed-width ioctl ABI and v1 arena layout.
- `dts/de1soc-doomgpu.dtsi`: static DT include with a 64 MiB default CMA pool.
- `dts/de1soc-doomgpu-3.12.dtsi`: conservative vendor-3.12 include used with
  a `cma=64M` kernel argument.
- `userspace/doomgpu_smoke.c`: ID/version/layout check, error reset, fixed
  arena configuration, command submission, fence/IRQ and counter check.

USB keyboard and mouse handling intentionally does not live in this driver.
The Doom appliance opens the HPS USB receiver's `/dev/input/event*` devices
through evdev. Ethernet likewise remains the normal HPS EMAC Linux device.

## Device Tree and CMA

The production node is one 4 KiB page at physical `0xff230000`:

```dts
doomgpu@ff230000 {
        compatible = "codex,de1soc-doomgpu-1.0";
        reg = <0xff230000 0x1000>;
        interrupt-parent = <&intc>;
        interrupts = <0 40 4>;
};
```

The interrupt tuple means GIC SPI index 40, level high, which is absolute SPI
72. It must match Platform Designer `hps_0.f2h_irq0` bit 0. Keep the single GPU
CSR page at lightweight-bridge offset `0x30000`; remove the old GHRD interrupt
capturer at that offset.

For a modern kernel, include `dts/de1soc-doomgpu.dtsi`. It declares a 64 MiB
global CMA pool, from which the driver obtains its 32 MiB allocation. Do not
add `dma-coherent`: the FPGA-to-SDRAM path is not ACP/cache coherent.

Many SoCFPGA 3.12 vendor trees do not attach a `shared-dma-pool` reliably.
For those trees, include `dts/de1soc-doomgpu-3.12.dtsi` and append `cma=64M` to
the bootargs instead. The kernel configuration needs `CONFIG_CMA=y` and
`CONFIG_DMA_CMA=y`. Verify reservation and allocation after boot:

```sh
dmesg | grep -i cma
dmesg | grep -i doomgpu
```

If the board tree names its SoC or interrupt-controller labels differently,
change only `&soc`/`&intc`; do not change the frozen register or IRQ values.
Runtime DT overlays are not assumed because they are not dependable in the
target 3.12 deployment.

## Build

No compiler is bundled or downloaded by these files. Point the build at an
already prepared ARMv7 kernel tree whose configuration exactly matches the
running board kernel:

```sh
cd linux
make KDIR=/path/to/linux-3.12 \
     ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- module
make CROSS_COMPILE=arm-linux-gnueabihf- userspace
```

Expected outputs are:

```text
linux/doomgpu.ko
linux/userspace/doomgpu-smoke
```

For an in-tree build, copy the driver/UAPI into the matching kernel source,
source `driver/Kconfig`, and add `obj-$(CONFIG_DE1SOC_DOOMGPU)` in the kernel
Makefile. The supplied top-level Makefile is the reproducible out-of-tree path.

## Deploy and smoke test

Copy the rebuilt DTB, `doomgpu.ko`, and `doomgpu-smoke` to the TF rootfs. After
booting the matching FPGA image and DTB:

```sh
insmod /lib/modules/$(uname -r)/extra/doomgpu.ko
ls -l /dev/doomgpu
/usr/bin/doomgpu-smoke
```

Expected final output includes:

```text
DOOMGPU_LINUX_SMOKE_PASS fence=534d4f4b submitted=3
```

The exact submitted count is 2 if the RTL does not advertise `FILL_RECT`. A
successful test also requires a matching ID/ABI, non-halted status, a completed
fence and increasing command and pixel counters. The driver installs a
deterministic grayscale palette on reset, so the smoke test displays a
dark-gray background and a brighter rectangle over VGA.

The smoke test calls `RESET_START`, which performs the required separate
`SOFT_RESET` and `RUN` writes and reprograms the kernel-owned arena,
front/back offsets, 320-byte stride and INDEX8 format. It then submits through
the direct-command CSR. A game backend follows the same UAPI, uploads the Doom
palette with `DOOMGPU_IOC_SET_PALETTE`, puts texture/table data at arena offsets
at or above `0x00070000`, and uses fences before CPU fallback or frame ownership
changes. Avalon waitrequest provides direct-command FIFO backpressure;
`SUBMIT` returns after every accepted 32-bit command word.

## Compatibility and unverified hardware points

- The source avoids post-3.12 convenience APIs (`devm_ioremap_resource`,
  `dma_set_mask_and_coherent`, `readl_poll_timeout`, managed reserved-memory
  attachment) and uses GNU89 kernel style. It still must be compiled against
  the exact vendor headers.
- `dma_addr_t` is constrained to 32 bits. On the final Platform Designer
  system, confirm that this DMA/bus address is the byte-address domain expected
  by the 128-bit F2SDRAM adapter; do not also shift it in RTL.
- Confirm that the implemented `SCAN_FORMAT=0` means INDEX8 before hardware
  deployment.
- Confirm W1C IRQ behavior and SPI 72 polarity on hardware.
- `dma_alloc_coherent` gives the noncached/coherent CPU mapping required for a
  non-ACP FPGA master. If a vendor kernel changes those semantics, validate
  visibility with a fence before running Doom.
- This skeleton deliberately rejects `COPY_RECT`, `SET_PALETTE`, and
  `END_FRAME` until their complete word-level command contracts are frozen.
