#!/usr/bin/env python3
"""Fetch the currently published 512-point PL convolution for diagnostics."""

from __future__ import annotations

import argparse
import socket
from pathlib import Path

from compare_board_to_pc import fetch_completed_pl_convolution


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--board", default="192.168.10.2")
    parser.add_argument("--port", type=int, default=5005)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.settimeout(1.0)
        payload = fetch_completed_pl_convolution(
            sock, (args.board, args.port))
    args.output.write_bytes(payload)
    print(f"LIVE_PL_CONV_BYTES={len(payload)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
