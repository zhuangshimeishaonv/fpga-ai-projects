#!/usr/bin/env python3
"""Board proof for frozen CIR browsing, edited trajectories, PL convolution and 3-D scene data."""

import binascii
import math
import socket
import struct
import time

from verify_realtime_vga import control, request_bulk, request_text


def status_fields(text):
    return dict(field.split("=", 1) for field in text.split())


def wait_model(sock, board, timeout=20.0):
    deadline = time.monotonic() + timeout
    seen_running = False
    while time.monotonic() < deadline:
        state = request_text(sock, board, "GET_MODEL_STATUS", 2.0)
        seen_running |= state in ("MODEL_QUEUED", "MODEL_RUNNING")
        if state == "MODEL_DONE":
            return seen_running
        if state == "MODEL_ERROR":
            raise RuntimeError("board model error")
        time.sleep(0.05)
    raise TimeoutError("model job")


def wait_convolution(sock, board, timeout=5.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        raw = request_bulk(sock, board, "GET_PL_CONV", 5, 2.0)
        if len(raw) == 512 * 8:
            values = struct.unpack("<1024f", raw)
            if all(math.isfinite(value) for value in values) and any(
                    value != 0.0 for value in values):
                return raw, max(abs(value) for value in values)
        time.sleep(0.05)
    raise RuntimeError("PL convolution is empty")


def parse_scene(raw):
    header = struct.unpack_from("<I8H3I", raw)
    magic = header[0]
    version, header_bytes, snapshot_bytes, record_bytes = header[1:5]
    snapshots, records = header[5:7]
    snapshot_offset, record_offset, total_bytes = header[-3:]
    if (magic, version, header_bytes, snapshot_bytes, record_bytes,
            snapshots, total_bytes) != (0x55534C43, 1, 32, 48, 32, 40,
                                        len(raw)):
        raise RuntimeError(f"bad cluster scene header {header}")
    coordinates = []
    births = deaths = 0
    for index in range(snapshots):
        item = struct.unpack_from("<8H8f", raw,
                                  snapshot_offset + index * snapshot_bytes)
        births += item[3]
        deaths += item[4]
        coordinates.extend((item[8:11], item[11:14]))
    states = set()
    for index in range(records):
        item = struct.unpack_from("<6H5f", raw,
                                  record_offset + index * record_bytes)
        states.add(item[3])
        coordinates.append(item[6:9])
    spans = tuple(max(point[axis] for point in coordinates) -
                  min(point[axis] for point in coordinates)
                  for axis in range(3))
    if any(span <= 0.0 or not math.isfinite(span) for span in spans):
        raise RuntimeError(f"degenerate 3-D scene {spans}")
    if not {1, 2, 3}.issubset(states) or births == 0 or deaths == 0:
        raise RuntimeError(
            f"missing cluster life cycle states={states} b={births} d={deaths}")
    return snapshots, records, spans, births, deaths


def run_model(sock, board, sequence, config):
    control(sock, board, 13, sequence, struct.pack("<9i", *config))
    wait_model(sock, board)
    h = request_bulk(sock, board, "GET_H", 2, 8.0)
    scene = request_bulk(sock, board, "GET_CLUSTER_SCENE", 6, 8.0)
    conv, peak = wait_convolution(sock, board)
    return binascii.crc32(h) & 0xFFFFFFFF, scene, conv, peak


def main():
    board = ("192.168.10.2", 5005)
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("192.168.10.1", 5005))
    sock.settimeout(0.1)

    before = status_fields(request_text(
        sock, board, "GET_REALTIME_STATUS", 2.0))
    time.sleep(2.0)
    after = status_fields(request_text(
        sock, board, "GET_REALTIME_STATUS", 2.0))
    if before["active_frame"] != after["active_frame"] or \
            after.get("playback") != "frozen":
        raise RuntimeError(f"CIR is not frozen: {before} -> {after}")

    baseline = (3, 20, 2, 1, 5, 4, 80, 20, 250000000)
    edited = (1, 20, 2, 18, 12, 2, 80, 10, 250000000)
    crc_a, scene_a, conv_a, peak_a = run_model(sock, board, 1, baseline)
    crc_b, scene_b, conv_b, peak_b = run_model(sock, board, 2, edited)
    if crc_a == crc_b or scene_a == scene_b:
        raise RuntimeError(
            f"edited trajectory did not change model crc={crc_a:08X}/{crc_b:08X}")

    control(sock, board, 5, 3, b"\x02")
    control(sock, board, 16, 4, struct.pack("<H", 17))
    selected = status_fields(request_text(
        sock, board, "GET_REALTIME_STATUS", 2.0))
    time.sleep(2.0)
    stable = status_fields(request_text(
        sock, board, "GET_REALTIME_STATUS", 2.0))
    if (selected["active_frame"] != "17" or stable["active_frame"] != "17" or
            stable["current_page"] != "2" or stable["total_frames"] != "40"):
        raise RuntimeError(f"manual frozen browse failed {selected} -> {stable}")

    scene_info = parse_scene(scene_b)
    print("FROZEN_BOARD_UI_PASS",
          f"baseline_h_crc={crc_a:08X}", f"edited_h_crc={crc_b:08X}",
          f"frame={stable['active_frame']}/{stable['total_frames']}",
          f"page={stable['current_page']}",
          f"conv_bytes={len(conv_b)} conv_peak={peak_b:.9g}",
          f"baseline_conv_peak={peak_a:.9g}",
          f"scene={scene_info}")


if __name__ == "__main__":
    main()
