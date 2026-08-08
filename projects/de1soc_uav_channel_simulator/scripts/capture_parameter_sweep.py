#!/usr/bin/env python3
"""Capture board-generated H/D for deterministic parameter regressions."""

from __future__ import annotations

import argparse
import json
import socket
import struct
import time
import zlib
from pathlib import Path

import numpy as np


MAGIC = 0x43485445
PORT = 5005
PATHS = 80
CASES = {
    "baseline": (3, 4, 2, 1, 5, 4, 80, 20, 250_000_000),
    "a2g_41": (3, 20, 2, 1, 5, 4, 80, 20, 250_000_000),
    "rx_linear": (1, 4, 2, 1, 5, 4, 80, 20, 250_000_000),
    "tx_circle": (3, 4, 2, 1, 5, 2, 80, 20, 250_000_000),
    "rx_speed": (3, 4, 2, 7, 5, 4, 80, 20, 250_000_000),
    "tx_speed": (3, 4, 2, 1, 11, 4, 80, 20, 250_000_000),
    "window_rate": (3, 5, 1, 1, 5, 4, 80, 20, 250_000_000),
    "carrier_500m": (3, 4, 2, 1, 5, 4, 80, 20, 500_000_000),
}


def control(sock: socket.socket, board: tuple[str, int], command: int,
            payload: bytes, sequence: int) -> None:
    header = struct.pack("<4sHHHHI", b"UAVC", 1, command, sequence,
                         len(payload), zlib.crc32(payload))
    sock.sendto(header + payload, board)
    deadline = time.monotonic() + 4.0
    while time.monotonic() < deadline:
        try:
            response, sender = sock.recvfrom(2048)
        except socket.timeout:
            continue
        if sender != board or len(response) < 16 or response[:4] != b"UAVR":
            continue
        version, returned_command, returned_sequence, length, crc = \
            struct.unpack_from("<HHHHI", response, 4)
        body = response[16:]
        if (version == 1 and returned_command == command and
                returned_sequence == sequence and len(body) == length and
                zlib.crc32(body) == crc):
            return
    raise TimeoutError(f"control command {command}")


def request_text(sock: socket.socket, board: tuple[str, int], command: str) -> str:
    sock.sendto(command.encode("ascii"), board)
    deadline = time.monotonic() + 2.0
    while time.monotonic() < deadline:
        try:
            response, sender = sock.recvfrom(2048)
        except socket.timeout:
            continue
        if sender == board and not response.startswith(struct.pack("<I", MAGIC)):
            return response.decode("ascii", "strict")
    raise TimeoutError(command)


def request_bulk(sock: socket.socket, board: tuple[str, int], command: str,
                 expected_type: int) -> bytes:
    sock.sendto(command.encode("ascii"), board)
    chunks: dict[int, tuple[int, bytes]] = {}
    packet_count = None
    session = None
    deadline = time.monotonic() + 10.0
    while packet_count is None or len(chunks) != packet_count:
        if time.monotonic() >= deadline:
            raise TimeoutError(f"bulk {command}")
        try:
            packet, sender = sock.recvfrom(2048)
        except socket.timeout:
            continue
        if sender != board or len(packet) < 32:
            continue
        magic, version, kind = struct.unpack_from("<IHH", packet, 0)
        packet_session = struct.unpack_from("<I", packet, 12)[0]
        index, count = struct.unpack_from("<HH", packet, 16)
        offset = struct.unpack_from("<I", packet, 20)[0]
        length = struct.unpack_from("<H", packet, 24)[0]
        crc = struct.unpack_from("<I", packet, 28)[0]
        body = packet[32:]
        if (magic != MAGIC or version != 1 or kind != expected_type or
                len(body) != length or zlib.crc32(body) != crc):
            continue
        if session is None:
            session, packet_count = packet_session, count
        if packet_session == session and count == packet_count:
            chunks[index] = (offset, body)
    total = max(offset + len(body) for offset, body in chunks.values())
    output = bytearray(total)
    for offset, body in chunks.values():
        output[offset:offset + len(body)] = body
    return bytes(output)


def pack_triples(h_bytes: bytes, d_bytes: bytes, frames: int) -> bytes:
    h_words = np.frombuffer(h_bytes, dtype="<f4")
    d_words = np.frombuffer(d_bytes, dtype="<f4")
    expected_h = (frames + 1) * PATHS * 2
    expected_d = (frames + 1) * PATHS
    if h_words.size != expected_h or d_words.size != expected_d:
        raise ValueError(
            f"H/D shape mismatch h={h_words.size} d={d_words.size} "
            f"expected={expected_h}/{expected_d}")
    triples = np.empty((frames, PATHS, 3), dtype="<f4")
    triples[..., :2] = h_words.reshape(frames + 1, PATHS, 2)[:frames]
    triples[..., 2] = d_words.reshape(frames + 1, PATHS)[:frames]
    return triples.tobytes()


def run_case(sock: socket.socket, board: tuple[str, int], output_root: Path,
             name: str, config: tuple[int, ...], sequence: int,
             timeout: float) -> dict[str, object]:
    case_dir = output_root / name
    case_dir.mkdir(parents=True, exist_ok=True)
    control(sock, board, 13, struct.pack("<9i", *config), sequence)
    started = time.monotonic()
    while True:
        state = request_text(sock, board, "GET_MODEL_STATUS")
        elapsed = time.monotonic() - started
        if state == "MODEL_DONE":
            break
        if state == "MODEL_ERROR" or elapsed > timeout:
            raise RuntimeError(f"{name}: {state} after {elapsed:.3f}s")
        time.sleep(0.25)
    h_bytes = request_bulk(sock, board, "GET_H", 2)
    d_bytes = request_bulk(sock, board, "GET_D", 3)
    frames = config[1] * config[2]
    packed = pack_triples(h_bytes, d_bytes, frames)
    (case_dir / "board_hd.bin").write_bytes(packed)
    metadata = {
        "case": name,
        "config": list(config),
        "frames": frames,
        "paths": PATHS,
        "generation_seconds": time.monotonic() - started,
        "board_crc32": f"{zlib.crc32(packed):08X}",
    }
    (case_dir / "board_metadata.json").write_text(
        json.dumps(metadata, indent=2), encoding="utf-8")
    print(json.dumps(metadata, separators=(",", ":")), flush=True)
    return metadata


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--local-ip", default="192.168.10.1")
    parser.add_argument("--board-ip", default="192.168.10.2")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--case", action="append", choices=sorted(CASES))
    parser.add_argument("--timeout", type=float, default=240.0)
    args = parser.parse_args()
    selected = args.case or list(CASES)
    args.output.mkdir(parents=True, exist_ok=True)
    board = (args.board_ip, PORT)
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind((args.local_ip, PORT))
        sock.settimeout(0.2)
        for sequence, name in enumerate(selected, 100):
            run_case(sock, board, args.output, name, CASES[name],
                     sequence, args.timeout)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
