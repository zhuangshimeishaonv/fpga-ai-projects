#!/usr/bin/env python3
import argparse
import socket

from verify_realtime_vga import parse_status, request_text


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("command", nargs="?", default="GET_MODEL_STATUS")
    args = parser.parse_args()
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("192.168.10.1", 5005))
    sock.settimeout(2.0)
    board = ("192.168.10.2", 5005)
    raw = request_text(sock, board, args.command, 2.0)
    print(raw)
    if raw.startswith("active_frame="):
        print(parse_status(raw))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
