#!/usr/bin/env python3
"""Time one board-generated H/D job without waiting for its full playback."""

import argparse
import socket
import struct
import time

from verify_realtime_vga import control, parse_status, request_bulk, request_text


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--duration", type=int, default=20)
    parser.add_argument("--rate", type=int, default=2)
    parser.add_argument("--local-ip", default="192.168.10.1")
    parser.add_argument("--board-ip", default="192.168.10.2")
    parser.add_argument("--port", type=int, default=5005)
    parser.add_argument("--profile-output", default="baseline_profile.bin")
    args = parser.parse_args()

    board = (args.board_ip, args.port)
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind((args.local_ip, args.port))
    sock.settimeout(0.1)
    config = struct.pack(
        "<9i", 3, args.duration, args.rate, 1, 5, 4,
        80, 20, 250000000)
    control(sock, board, 13, 0x4200, config)
    started = time.monotonic()
    while True:
        state = request_text(sock, board, "GET_MODEL_STATUS", 2.0)
        elapsed = time.monotonic() - started
        print(f"MODEL elapsed={elapsed:.3f}s state={state}")
        if state == "MODEL_DONE":
            break
        if state == "MODEL_ERROR" or elapsed > 60.0:
            raise SystemExit(f"model failed: {state}")
        time.sleep(0.1)

    profile = request_bulk(sock, board, "GET_MODEL_PROFILE", 9)
    with open(args.profile_output, "wb") as stream:
        stream.write(profile)
    print("PIPELINE", request_text(sock, board, "GET_PIPELINE_STATUS"))
    previous = None
    transitions = 0
    observe_until = time.monotonic() + 3.0
    while time.monotonic() < observe_until:
        status = parse_status(request_text(
            sock, board, "GET_REALTIME_STATUS", 1.0))
        current = status["active_frame"]
        if current != previous:
            print("PLAYBACK", " ".join(f"{k}={v}" for k, v in status.items()))
            if previous is not None:
                transitions += 1
            previous = current
        time.sleep(0.05)
    if transitions < 4:
        raise SystemExit(f"snapshot playback stalled: transitions={transitions}")
    print(f"MODEL_BENCHMARK_PASS total_s={elapsed:.3f} transitions={transitions}")


if __name__ == "__main__":
    main()
