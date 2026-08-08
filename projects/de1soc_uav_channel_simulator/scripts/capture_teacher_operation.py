#!/usr/bin/env python3
"""Capture two real DE1-SoC model runs for an operation-only demo video.

This script is intended to run on the cable host.  It configures the running
bare-metal application over UDP, polls the real model-job state, and reads the
visible 640x480 framebuffer through the board Ethernet interface at each
operation boundary.  JTAG is used only before this script to load the SOF and
runtime; no synthetic framebuffer is produced here.
"""

from __future__ import annotations

import argparse
import binascii
import time
from pathlib import Path

import socket
import struct

from verify_realtime_vga import control, request_bulk, request_text


BASELINE = (3, 20, 2, 1, 5, 4, 80, 20, 250_000_000)
EDITED = (1, 20, 2, 18, 12, 2, 80, 20, 500_000_000)


def set_page(sock: socket.socket, board: tuple[str, int], page: int,
             sequence: int) -> None:
    control(sock, board, 5, sequence, bytes((page,)))


def configure_and_queue(sock: socket.socket, board: tuple[str, int],
                        config: tuple[int, ...], sequence: int) -> None:
    payload = struct.pack("<9i", *config)
    control(sock, board, 13, sequence, payload)


def wait_for_state(sock: socket.socket, board: tuple[str, int],
                   wanted: str, timeout: float = 30.0) -> str:
    deadline = time.monotonic() + timeout
    last = ""
    while time.monotonic() < deadline:
        last = request_text(sock, board, "GET_MODEL_STATUS", 2.0)
        if last == wanted:
            return last
        time.sleep(0.15)
    raise TimeoutError(f"waiting for {wanted}, last={last}")


def wait_done(
    sock: socket.socket,
    board: tuple[str, int],
    output: Path,
    label: str,
    log,
) -> None:
    """Poll the real model state until MODEL_DONE.

    Live framebuffers are fetched only through Ethernet.  JTAG is never opened
    while Cortex-A9 is executing the model.
    """

    deadline = time.monotonic() + 240.0
    last_capture = 0.0
    running_frame = 0
    while time.monotonic() < deadline:
        try:
            state = request_text(sock, board, "GET_MODEL_STATUS", 8.0)
        except TimeoutError:
            log.write(f"{time.monotonic():.3f} {label} state=STATUS_RETRY\n")
            log.flush()
            continue
        elapsed = time.monotonic()
        log.write(f"{elapsed:.3f} {label} state={state}\n")
        log.flush()
        if state == "MODEL_RUNNING" and elapsed - last_capture >= 0.8:
            capture_frame(f"{label}_running_{running_frame:02d}", sock,
                          board, output, log)
            running_frame += 1
            last_capture = time.monotonic()
        if state == "MODEL_DONE":
            return
        if state == "MODEL_ERROR":
            raise RuntimeError(f"{label}: MODEL_ERROR")
        time.sleep(0.25)
    raise TimeoutError(f"{label}: model did not complete")


def capture_frame(label: str, sock: socket.socket,
                  board: tuple[str, int], output: Path, log) -> Path:
    """Fetch the exact visible RGB565 framebuffer through board Ethernet."""

    raw = request_bulk(sock, board, "GET_FRAMEBUFFER", 10, 20.0)
    if len(raw) != 640 * 480 * 2:
        raise RuntimeError(f"bad framebuffer size: {len(raw)}")
    target = output / f"{label}.rgb565"
    target.write_bytes(raw)
    log.write(f"FRAME {label} {target.name} {target.stat().st_size}\n")
    log.flush()
    return target


def run() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--local-ip", default="192.168.10.1")
    parser.add_argument("--board-ip", default="192.168.10.2")
    parser.add_argument("--port", type=int, default=5005)
    args = parser.parse_args()

    args.output.mkdir(parents=True, exist_ok=True)
    board = (args.board_ip, args.port)
    log_path = args.output / "operation.log"
    with log_path.open("w", encoding="utf-8") as log:
        log.write("TEACHER_OPERATION_CAPTURE_BEGIN\n")
        log.write(f"BASELINE={BASELINE}\nEDITED={EDITED}\n")
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.bind((args.local_ip, args.port))
            sock.settimeout(0.2)
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 * 1024 * 1024)

            # Run 1: show the real baseline parameter page, then queue the
            # exact values and poll the real model job to completion.
            set_page(sock, board, 6, 0x7100)
            capture_frame("run1_parameters_before", sock, board,
                          args.output, log)
            configure_and_queue(sock, board, BASELINE, 0x7101)
            wait_done(
                sock, board, args.output, "run1", log)
            run1_h = request_bulk(sock, board, "GET_H", 2, 20.0)
            run1_h_crc = binascii.crc32(run1_h) & 0xFFFFFFFF
            log.write(f"RUN1_H bytes={len(run1_h)} crc32={run1_h_crc:08x}\n")
            set_page(sock, board, 0, 0x7102)
            capture_frame("run1_result_page0", sock, board,
                          args.output, log)
            set_page(sock, board, 2, 0x7103)
            capture_frame("run1_result_page2", sock, board,
                          args.output, log)

            # Run 2: queue changed RX/TX trajectories, speeds and carrier.
            # The applied parameter page is captured after completion, before
            # the result pages, so the video shows the actual A/B change.
            set_page(sock, board, 6, 0x7200)
            capture_frame("run2_parameters_before_change", sock, board,
                          args.output, log)
            configure_and_queue(sock, board, EDITED, 0x7201)
            wait_done(
                sock, board, args.output, "run2", log)
            run2_h = request_bulk(sock, board, "GET_H", 2, 20.0)
            run2_h_crc = binascii.crc32(run2_h) & 0xFFFFFFFF
            log.write(f"RUN2_H bytes={len(run2_h)} crc32={run2_h_crc:08x}\n")
            log.flush()
            if run1_h_crc == run2_h_crc and run1_h == run2_h:
                raise RuntimeError("parameter change produced identical H data")
            set_page(sock, board, 6, 0x7202)
            capture_frame("run2_parameters_applied", sock, board,
                          args.output, log)
            set_page(sock, board, 0, 0x7203)
            capture_frame("run2_result_page0", sock, board,
                          args.output, log)
            set_page(sock, board, 2, 0x7204)
            capture_frame("run2_result_page2", sock, board,
                          args.output, log)
            set_page(sock, board, 0, 0x7205)

        log.write("TEACHER_OPERATION_CAPTURE_PASS\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(run())
