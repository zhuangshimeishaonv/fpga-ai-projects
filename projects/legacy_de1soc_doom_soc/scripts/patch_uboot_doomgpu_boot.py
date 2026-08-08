#!/usr/bin/env python3
"""Patch raw U-Boot to load the matching DoomGPU RBF, DTB and Linux."""

from pathlib import Path
import argparse
import hashlib


COMMAND = (
    "bootcmd_dhcp=sleep 3;mmc dev 0;mmc rescan;"
    "fatload mmc 0:1 0x04000000 soc_system.rbf;"
    "fpga load 0 0x04000000 ${filesize};bridge enable;"
    "fatload mmc 0:1 0x01000000 zImage;"
    "fatload mmc 0:1 0x02000000 socfpga.dtb;"
    # The Terasic altfb driver derives its physical framebuffer from the top
    # of visible RAM.  Keep the full 1 GiB visible so it selects 0x3f000000,
    # matching the fixed address in the DE1_SoC_FB FPGA frame reader.
    "setenv bootargs console=ttyS0,115200 root=/dev/mmcblk0p2 rw rootwait cma=64M;"
    "bootz 0x01000000 - 0x02000000"
).encode("ascii")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    blob = bytearray(args.input.read_bytes())
    prefix = b"bootcmd_dhcp="
    start = blob.find(prefix)
    if start < 0:
        raise SystemExit("bootcmd_dhcp environment entry not found")
    end = blob.find(b"\0", start)
    if end < 0 or len(COMMAND) > end - start:
        raise SystemExit("boot command does not fit default environment entry")
    blob[start:end] = COMMAND + b" " * (end - start - len(COMMAND))
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(blob)
    print(f"DOOMGPU_BOOT_UBOOT_READY bytes={len(blob)} command_bytes={len(COMMAND)} sha256={hashlib.sha256(blob).hexdigest().upper()}")
    print(COMMAND.decode("ascii"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
