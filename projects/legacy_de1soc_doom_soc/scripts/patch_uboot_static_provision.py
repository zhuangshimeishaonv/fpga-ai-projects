#!/usr/bin/env python3
"""Patch the raw U-Boot default environment for direct-link static TFTP."""

from pathlib import Path
import argparse
import hashlib


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--board-ip", default="192.168.1.3")
    parser.add_argument("--server-ip", default="192.168.1.143")
    args = parser.parse_args()

    blob = bytearray(args.input.read_bytes())
    prefix = b"bootcmd_dhcp="
    start = blob.find(prefix)
    if start < 0:
        raise SystemExit("bootcmd_dhcp default environment entry not found")
    end = blob.find(b"\0", start)
    if end < 0:
        raise SystemExit("unterminated bootcmd_dhcp entry")

    command = (
        f"bootcmd_dhcp=sleep 5;setenv ipaddr {args.board_ip};"
        "setenv netmask 255.255.255.0;"
        f"setenv serverip {args.server_ip};"
        "tftpboot ${scriptaddr} boot.env;"
        "env import -t ${scriptaddr} ${filesize};run provision"
    ).encode("ascii")
    capacity = end - start
    if len(command) > capacity:
        raise SystemExit(f"replacement needs {len(command)} bytes, only {capacity} available")
    blob[start:end] = command + b" " * (capacity - len(command))

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(blob)
    print(f"STATIC_UBOOT_READY bytes={len(blob)} sha256={hashlib.sha256(blob).hexdigest().upper()}")
    print(command.decode("ascii"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
