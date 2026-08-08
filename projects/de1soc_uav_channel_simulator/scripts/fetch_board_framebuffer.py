#!/usr/bin/env python3
"""Fetch the currently visible DE1-SoC VGA framebuffer over Ethernet."""

from __future__ import annotations

import argparse
import socket
from pathlib import Path

from verify_realtime_vga import request_bulk


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("--local-ip", default="192.168.10.1")
    parser.add_argument("--board-ip", default="192.168.10.2")
    parser.add_argument("--port", type=int, default=5005)
    args = parser.parse_args()

    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind((args.local_ip, args.port))
        sock.settimeout(0.2)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 * 1024 * 1024)
        raw = request_bulk(
            sock, (args.board_ip, args.port), "GET_FRAMEBUFFER", 10, 20.0)

    expected = 640 * 480 * 2
    if len(raw) != expected:
        raise RuntimeError(f"expected {expected} RGB565 bytes, received {len(raw)}")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(raw)
    print(f"FRAMEBUFFER_PASS bytes={len(raw)} output={args.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
