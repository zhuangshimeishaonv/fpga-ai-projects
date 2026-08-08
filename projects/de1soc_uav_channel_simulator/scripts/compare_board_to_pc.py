#!/usr/bin/env python3
"""Compare live DE1-SoC H/D and convolution against the PC model.

The script fetches board-produced arrays over the production UDP bulk
protocol, compares them against the native PC build of the same source and
random streams, then sends the measured metrics to the runtime status record.
The former dedicated PC-comparison VGA page is no longer part of the UI.
"""

from __future__ import annotations

import argparse
import socket
import struct
import time
import zlib
from pathlib import Path

import numpy as np


MAGIC = 0x43485445
SNAPSHOTS = 41
PATHS = 80


def recv_bulk(sock: socket.socket, board: tuple[str, int], command: bytes,
              expected_type: int) -> bytes:
    sock.sendto(command, board)
    chunks: dict[int, tuple[int, bytes]] = {}
    packet_count = None
    session = None
    deadline = time.monotonic() + 8.0
    while packet_count is None or len(chunks) != packet_count:
        if time.monotonic() >= deadline:
            raise TimeoutError(f"bulk timeout for {command.decode()}")
        try:
            packet, _ = sock.recvfrom(2048)
        except socket.timeout:
            continue
        if len(packet) < 32:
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


def control(sock: socket.socket, board: tuple[str, int], command: int,
            payload: bytes, sequence: int = 1) -> None:
    header = struct.pack("<4sHHHHI", b"UAVC", 1, command, sequence,
                         len(payload), zlib.crc32(payload))
    sock.sendto(header + payload, board)
    deadline = time.monotonic() + 3.0
    while time.monotonic() < deadline:
        try:
            packet, _ = sock.recvfrom(2048)
        except socket.timeout:
            continue
        if len(packet) >= 16 and packet[:4] == b"UAVR":
            version, reply_command, reply_sequence, length, crc = \
                struct.unpack_from("<HHHHI", packet, 4)
            body = packet[16:]
            if (version == 1 and reply_command == command and
                    reply_sequence == sequence and len(body) == length and
                    zlib.crc32(body) == crc):
                return
    raise TimeoutError(f"control timeout for command {command}")


def upload_q20_waveform(sock: socket.socket, board: tuple[str, int],
                        source_q20: np.ndarray) -> None:
    for offset in range(0, source_q20.size, 128):
        chunk = source_q20[offset:offset + 128].astype("<i4", copy=False)
        payload = struct.pack("<IH", offset, chunk.size) + chunk.tobytes()
        control(sock, board, 15, payload, sequence=20 + offset // 128)


def fetch_completed_pl_convolution(sock: socket.socket,
                                   board: tuple[str, int],
                                   source_q20: np.ndarray) -> bytes:
    """Start and fetch a fresh deterministic 512-sample PL segment.

    A previously completed result remains readable after H/D is replaced.
    Reusing it silently compares new coefficients against a stale convolution,
    so acceptance must unconditionally start a new segment.
    """
    upload_q20_waveform(sock, board, source_q20)
    control(sock, board, 1, struct.pack("<BBH", 1, 0, 512), sequence=10)
    deadline = time.monotonic() + 5.0
    while time.monotonic() < deadline:
        time.sleep(0.05)
        pl_bytes = recv_bulk(sock, board, b"GET_PL_CONV", 5)
        if len(pl_bytes) >= 512 * 2 * 4:
            return pl_bytes
    raise TimeoutError("PL convolution did not publish 512 completed samples")


def nmse_db(reference: np.ndarray, candidate: np.ndarray) -> float:
    error = np.sum(np.abs(candidate - reference) ** 2)
    signal = np.sum(np.abs(reference) ** 2)
    return float("-inf") if error == 0 else float(10 * np.log10(error / signal))


def deterministic_source() -> tuple[np.ndarray, np.ndarray]:
    state = 1937
    source_float = np.empty(512, dtype=np.float64)
    for index in range(source_float.size):
        state = (1664525 * state + 1013904223) & 0xffffffff
        signed = state if state < 0x80000000 else state - 0x100000000
        source_float[index] = 0.45 * signed / 2147483648.0
    scaled = source_float * 1048576.0
    source_q20 = np.clip(np.trunc(scaled + np.where(
        scaled >= 0, 0.5, -0.5)), -1048576, 1048575).astype(np.int64)
    return source_float, source_q20


def q20_convolution(h: np.ndarray, d: np.ndarray,
                    source_float: np.ndarray,
                    source_q20: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    def float32_to_q20(values: np.ndarray) -> np.ndarray:
        values_f32 = values.astype(np.float32)
        scaled = (values_f32 * np.float32(1048576.0)).astype(np.float32)
        biased = scaled + np.where(
            scaled >= 0, np.float32(0.5), np.float32(-0.5))
        return np.clip(np.trunc(biased), -1048576, 1048575).astype(np.int64)

    re = float32_to_q20(h[0].real)
    im = float32_to_q20(h[0].imag)
    delay_f32 = d[0].astype(np.float32)
    delay = np.clip(np.trunc(
        (delay_f32 * np.float32(100000000.0) + np.float32(0.5))
        .astype(np.float32)), 0, 1023).astype(np.int64)
    acc_re = np.zeros(512, dtype=np.int64)
    acc_im = np.zeros(512, dtype=np.int64)
    float_reference = np.zeros(512, dtype=np.complex128)
    for path in range(PATHS):
        shift = int(delay[path])
        if shift >= 512:
            continue
        acc_re[shift:] += source_q20[:512 - shift] * re[path]
        acc_im[shift:] += source_q20[:512 - shift] * im[path]
        float_reference[shift:] += source_float[:512 - shift] * h[0, path]
    def finish(acc: np.ndarray) -> np.ndarray:
        rounded = np.right_shift(
            acc + np.where(acc >= 0, 524288, 524287), 20)
        return np.clip(rounded, -1048576, 1048575).astype(np.float64) / 1048576.0
    return finish(acc_re) + 1j * finish(acc_im), float_reference


def load_reference(h_path: Path, d_path: Path) -> tuple[np.ndarray, np.ndarray, bytes]:
    h_raw = h_path.read_bytes()
    d_raw = d_path.read_bytes()
    h_words = np.frombuffer(h_raw, dtype="<f4")
    d = np.frombuffer(d_raw, dtype="<f4")
    if h_words.size != SNAPSHOTS * PATHS * 2 or d.size != SNAPSHOTS * PATHS:
        raise ValueError("PC reference does not contain packed 41x80 H/D")
    h_words = h_words.reshape(SNAPSHOTS, PATHS, 2)
    h = h_words[..., 0].astype(np.float64) + 1j * h_words[..., 1]
    d = d.reshape(SNAPSHOTS, PATHS).astype(np.float64)
    return compact_reference_pairs(h, d)


def compact_reference_pairs(
        h: np.ndarray, d: np.ndarray) -> tuple[np.ndarray, np.ndarray, bytes]:
    """Mirror commit_arm_model_output() without separating H from D.

    The native generator exports raw model rows that can contain invalid holes.
    The board validates H and D as a pair, rejects delays outside the 1024-point
    convolution arena, compacts surviving pairs to the left, and zero-fills the
    rest of each row.  Numerical and CRC comparisons must use that same public
    representation.
    """
    compact_h = np.zeros((SNAPSHOTS, PATHS), dtype=np.complex128)
    compact_d = np.zeros((SNAPSHOTS, PATHS), dtype=np.float64)
    for snapshot in range(SNAPSHOTS):
        write_index = 0
        for path in range(PATHS):
            coefficient = h[snapshot, path]
            delay = d[snapshot, path]
            if (not np.isfinite(coefficient.real) or
                    not np.isfinite(coefficient.imag) or
                    not np.isfinite(delay) or coefficient == 0 or
                    delay <= 0 or delay >= 1):
                continue
            delay_f32 = np.float32(delay)
            delay_samples = int(np.float32(
                delay_f32 * np.float32(100000000.0) + np.float32(0.5)))
            if delay_samples >= 1024:
                continue
            compact_h[snapshot, write_index] = coefficient
            compact_d[snapshot, write_index] = delay
            write_index += 1

    packed_h = np.empty((SNAPSHOTS, PATHS, 2), dtype="<f4")
    packed_h[..., 0] = compact_h.real
    packed_h[..., 1] = compact_h.imag
    packed_d = compact_d.astype("<f4")
    return compact_h, compact_d, packed_h.tobytes() + packed_d.tobytes()


def main() -> int:
    root = Path(__file__).resolve().parents[1]
    default_dir = root / "software/channel_model_port/build/native"
    parser = argparse.ArgumentParser()
    parser.add_argument("--board", default="192.168.10.2")
    parser.add_argument("--port", type=int, default=5005)
    parser.add_argument("--reference-h", type=Path,
                        default=default_dir / "generated_h.bin")
    parser.add_argument("--reference-d", type=Path,
                        default=default_dir / "generated_d.bin")
    parser.add_argument("--no-vga", action="store_true")
    args = parser.parse_args()

    h_ref, d_ref, reference_bytes = load_reference(
        args.reference_h, args.reference_d)
    board = (args.board, args.port)
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.settimeout(1.0)
        h_bytes = recv_bulk(sock, board, b"GET_H", 2)
        d_bytes = recv_bulk(sock, board, b"GET_D", 3)
        source_float, source_q20 = deterministic_source()
        pl_bytes = fetch_completed_pl_convolution(sock, board, source_q20)
        h_words = np.frombuffer(h_bytes, dtype="<f4").reshape(SNAPSHOTS, PATHS, 2)
        h_board = h_words[..., 0].astype(np.float64) + 1j * h_words[..., 1]
        d_board = np.frombuffer(d_bytes, dtype="<f4").reshape(SNAPSHOTS, PATHS)
        valid = np.isfinite(h_ref) & (h_ref != 0) & (d_ref > 0) & (d_ref < 1)
        h_scaled = h_board * 1048576.0
        h_q20 = (np.clip(np.trunc(h_scaled.real + np.where(
            h_scaled.real >= 0, 0.5, -0.5)), -1048576, 1048575) +
            1j * np.clip(np.trunc(h_scaled.imag + np.where(
                h_scaled.imag >= 0, 0.5, -0.5)), -1048576, 1048575)) / 1048576.0
        h_nmse = nmse_db(h_ref[valid], h_q20[valid])
        delay_error = float(np.max(np.abs(d_board[valid] - d_ref[valid])) * 100e6)
        expected_conv, float_conv = q20_convolution(
            h_ref, d_ref, source_float, source_q20)
        pl_words = np.frombuffer(pl_bytes, dtype="<f4")
        if pl_words.size < 1024:
            raise ValueError("board has no completed 512-point PL convolution")
        pl = pl_words[:1024].reshape(512, 2)
        pl_complex = pl[:, 0].astype(np.float64) + 1j * pl[:, 1]
        implementation_nmse = nmse_db(expected_conv, pl_complex)
        conv_nmse = nmse_db(float_conv, pl_complex)
        mask_equal = np.array_equal(h_ref != 0, h_q20 != 0)
        passed = (h_nmse <= -100 and conv_nmse <= -100 and
                  implementation_nmse <= -140 and
                  delay_error <= 0.5 and mask_equal)
        reference_crc = zlib.crc32(reference_bytes)
        board_crc = zlib.crc32(h_bytes + d_bytes)
        if not args.no_vga:
            h_mdb = -2147483647 if not np.isfinite(h_nmse) else round(h_nmse * 1000)
            conv_mdb = -2147483647 if not np.isfinite(conv_nmse) else round(conv_nmse * 1000)
            payload = struct.pack("<iiIIII", h_mdb,
                                  conv_mdb,
                                  round(delay_error * 65536), reference_crc,
                                  board_crc, int(passed))
            control(sock, board, 14, payload)

    print(f"h_nmse_db={h_nmse:.6f}")
    print(f"convolution_nmse_db={conv_nmse:.6f}")
    print(f"fixed_point_implementation_nmse_db={implementation_nmse:.6f}")
    print(f"maximum_delay_error_samples={delay_error:.9f}")
    print(f"path_mask_equal={str(mask_equal).lower()}")
    print(f"pc_crc32={reference_crc:08X}")
    print(f"board_crc32={board_crc:08X}")
    print("PC_BOARD_VGA_COMPARISON_" + ("PASS" if passed else "FAIL"))
    return 0 if passed else 2


if __name__ == "__main__":
    raise SystemExit(main())
