#!/usr/bin/env python3
"""Legacy-named probe: verify that a generated model now stays frozen."""

import argparse
import socket
import time

from verify_realtime_vga import parse_status, request_text


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--seconds", type=float, default=4.0)
    parser.add_argument("--local-ip", default="192.168.10.1")
    parser.add_argument("--board-ip", default="192.168.10.2")
    parser.add_argument("--port", type=int, default=5005)
    args = parser.parse_args()
    board = (args.board_ip, args.port)
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind((args.local_ip, args.port))
    sock.settimeout(0.1)
    deadline = time.monotonic() + args.seconds
    sequence = []
    while time.monotonic() < deadline:
        status = parse_status(request_text(
            sock, board, "GET_REALTIME_STATUS", 1.0))
        sequence.append(status["active_frame"])
        time.sleep(0.05)
    if (not sequence or status["total_frames"] != 40 or
            len(set(sequence)) != 1 or status.get("playback") != "frozen"):
        raise SystemExit(
            f"FROZEN_PLAYBACK_FAIL total={status['total_frames']} sequence={sequence}")
    print(f"FROZEN_PLAYBACK_PASS frame={sequence[0]} samples={len(sequence)}")


if __name__ == "__main__":
    main()
