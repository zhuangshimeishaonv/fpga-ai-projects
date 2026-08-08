#!/usr/bin/env python3
"""Patch the known DE1-SoC U-Boot payload for a JTAG-only p3 restore."""

from __future__ import annotations

import argparse
import hashlib
from pathlib import Path


EXPECTED_INPUT_SHA256 = "829b509054372fd1101afaa2aa18c045947340aa9c804356e4db5183a0433a36"
PASS_WORD = "50415353"  # ASCII PASS
FAIL_WORD = "4641494c"  # ASCII FAIL


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()

    blob = bytearray(args.input.read_bytes())
    digest = hashlib.sha256(blob).hexdigest()
    if digest != EXPECTED_INPUT_SHA256:
        raise ValueError(f"unexpected input U-Boot SHA256: {digest}")

    prefix = b"bootcmd_dhcp="
    start = blob.find(prefix)
    if start < 0:
        raise ValueError("bootcmd_dhcp entry not found")
    end = blob.find(b"\0", start)
    if end < 0:
        raise ValueError("unterminated bootcmd_dhcp entry")

    command = (
        "bootcmd_dhcp="
        "if mmc dev 0 && mmc rescan && part start mmc 0 3 p3start && "
        "mmc write 0x10000000 ${p3start} 0x800 && "
        "mmc read 0x11000000 ${p3start} 0x800;then "
        "crc32 0x11000000 0x100000 verifycrc;"
        "if test ${verifycrc} = 160e3ffa;then "
        f"mw.l 0x12000000 0x{PASS_WORD} 1;"
        "else "
        f"mw.l 0x12000000 0x{FAIL_WORD} 1;"
        "fi;"
        "else "
        f"mw.l 0x12000000 0x{FAIL_WORD} 1;"
        "fi;"
        "while true;do sleep 1;done"
    ).encode("ascii")

    capacity = end - start
    if len(command) > capacity:
        raise ValueError(f"restore command is too long: {len(command)} > {capacity}")
    blob[start:end] = command + b" " * (capacity - len(command))

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(blob)
    print(f"INPUT_SHA256={digest}")
    print(f"PATCH_OFFSET=0x{start:X}")
    print(f"PATCH_CAPACITY={capacity}")
    print(f"PATCH_LENGTH={len(command)}")
    print(f"OUTPUT_SHA256={hashlib.sha256(blob).hexdigest()}")
    print(f"PASS_WORD=0x{PASS_WORD}")
    print(f"FAIL_WORD=0x{FAIL_WORD}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
