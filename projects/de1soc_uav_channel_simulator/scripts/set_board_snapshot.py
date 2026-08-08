#!/usr/bin/env python3
"""Select one frozen H/D state on the DE1-SoC runtime."""

import argparse
import socket
import struct

from verify_realtime_vga import control, parse_status, request_text


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("snapshot", type=int, choices=range(40),
                        help="zero-based frozen H/D state")
    parser.add_argument("--page", type=int, choices=range(7), default=0)
    parser.add_argument("--local-ip", default="192.168.10.1")
    parser.add_argument("--board-ip", default="192.168.10.2")
    parser.add_argument("--port", type=int, default=5005)
    args = parser.parse_args()
    board = (args.board_ip, args.port)
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind((args.local_ip, args.port))
    sock.settimeout(0.1)
    control(sock, board, 16, 0x6100 + args.snapshot,
            struct.pack("<H", args.snapshot))
    control(sock, board, 5, 0x6200 + args.page, bytes((args.page,)))
    status = parse_status(request_text(
        sock, board, "GET_REALTIME_STATUS", 2.0))
    if status["active_frame"] != args.snapshot or \
            status["current_page"] != args.page or \
            status.get("playback") != "frozen":
        raise SystemExit(f"SNAPSHOT_SELECT_FAIL {status}")
    print("SNAPSHOT_SELECT_PASS",
          f"frame={status['active_frame'] + 1}/{status['total_frames']}",
          f"page={status['current_page']}")


if __name__ == "__main__":
    main()
