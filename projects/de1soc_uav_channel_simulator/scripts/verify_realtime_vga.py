#!/usr/bin/env python3
"""Exercise a short board-generated channel window and prove VGA refresh."""

import argparse
import binascii
import socket
import struct
import time


BULK = struct.Struct("<IHHHHIHHIHHI")


def transact(sock, board, payload, timeout=1.0):
    deadline = time.monotonic() + timeout
    sock.sendto(payload, board)
    while time.monotonic() < deadline:
        try:
            data, sender = sock.recvfrom(2048)
        except socket.timeout:
            continue
        if sender == board:
            return data
    raise TimeoutError(payload.decode("ascii", "replace"))


def control(sock, board, command, sequence, payload=b""):
    header = struct.pack(
        "<4sHHHHI", b"UAVC", 1, command, sequence, len(payload),
        binascii.crc32(payload) & 0xFFFFFFFF)
    response = transact(sock, board, header + payload, 3.0)
    if len(response) != 56 or response[:4] != b"UAVR":
        raise RuntimeError(f"bad control response {response!r}")
    version, returned_command, returned_sequence, size, crc = struct.unpack_from(
        "<HHHHI", response, 4)
    body = response[16:]
    if (version, returned_command, returned_sequence, size) != (
            1, command, sequence, len(body)):
        raise RuntimeError("control header mismatch")
    if binascii.crc32(body) & 0xFFFFFFFF != crc:
        raise RuntimeError("control CRC mismatch")
    return struct.unpack("<10I", body)


def request_text(sock, board, command, timeout=2.0):
    expected = {
        "GET_MODEL_STATUS": b"MODEL_",
        "GET_REALTIME_STATUS": b"active_frame=",
        "GET_PIPELINE_STATUS": b"core_id=",
    }.get(command, b"")
    deadline = time.monotonic() + timeout
    sock.sendto(command.encode("ascii"), board)
    while time.monotonic() < deadline:
        try:
            data, sender = sock.recvfrom(2048)
        except socket.timeout:
            continue
        if sender == board and data.startswith(expected):
            return data.decode("ascii", "strict")
    raise TimeoutError(command)


def parse_status(text):
    parsed = {}
    for key, value in (field.split("=", 1) for field in text.split()):
        try:
            parsed[key] = int(value, 0)
        except ValueError:
            parsed[key] = value
    return parsed


def request_bulk(sock, board, command, expected_type, timeout=5.0):
    sock.sendto(command.encode("ascii"), board)
    deadline = time.monotonic() + timeout
    packets = {}
    session = None
    total = None
    while time.monotonic() < deadline:
        try:
            packet, sender = sock.recvfrom(2048)
        except socket.timeout:
            continue
        if sender != board or len(packet) < BULK.size:
            continue
        fields = BULK.unpack_from(packet)
        magic, version, packet_type, _, header_bytes, packet_session, index, count, offset, length, _, crc = fields
        body = packet[header_bytes:]
        if (magic != 0x43485445 or version != 1 or
                packet_type != expected_type or header_bytes != 32 or
                len(body) != length or
                binascii.crc32(body) & 0xFFFFFFFF != crc):
            continue
        if session is None:
            session, total = packet_session, count
        if packet_session == session and count == total:
            packets[index] = (offset, body)
        if total is not None and len(packets) == total:
            break
    if total is None or len(packets) != total:
        raise TimeoutError(f"incomplete bulk {command}: {len(packets)}/{total}")
    size = max(offset + len(body) for offset, body in packets.values())
    result = bytearray(size)
    for offset, body in packets.values():
        result[offset:offset + len(body)] = body
    return bytes(result)


def decode_hd_frame(raw):
    if len(raw) < 32:
        raise RuntimeError("short H/D frame")
    magic, version, header_bytes, sequence, snapshot, paths, time_us, model_hash, source, frames = struct.unpack_from(
        "<IHHIHHIIII", raw)
    if magic != 0x31464448 or version != 1 or header_bytes != 32:
        raise RuntimeError("bad H/D frame header")
    values = list(struct.iter_unpack("<fff", raw[header_bytes:]))
    if len(values) != paths:
        raise RuntimeError("bad H/D path count")
    return snapshot, paths, time_us, model_hash, source, frames, values


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--local-ip", default="192.168.10.1")
    parser.add_argument("--board-ip", default="192.168.10.2")
    parser.add_argument("--port", type=int, default=5005)
    parser.add_argument("--duration", type=int, default=4)
    parser.add_argument("--rate", type=int, default=2)
    parser.add_argument("--model-timeout", type=float, default=240.0)
    parser.add_argument("--output", default="realtime_hd_capture.bin")
    parser.add_argument("--profile-output", default="model_profile.bin")
    args = parser.parse_args()
    board = (args.board_ip, args.port)
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind((args.local_ip, args.port))
    sock.settimeout(0.1)
    print("BEFORE", request_text(sock, board, "GET_REALTIME_STATUS"))
    print("PIPELINE_BEFORE", request_text(
        sock, board, "GET_PIPELINE_STATUS"))
    config = struct.pack("<9i", 3, args.duration, args.rate, 1, 5, 4,
                         80, 20, 250000000)
    control(sock, board, 13, 1, config)
    started = time.monotonic()
    while True:
        try:
            state = request_text(sock, board, "GET_MODEL_STATUS", 1.0)
        except TimeoutError:
            state = "NO_REPLY"
        elapsed = time.monotonic() - started
        print(f"MODEL elapsed={elapsed:.3f}s state={state}")
        if state == "MODEL_DONE":
            break
        if state == "MODEL_ERROR" or elapsed > args.model_timeout:
            raise RuntimeError(f"model failed or timed out: {state}")
        time.sleep(0.25)

    pipeline = parse_status(request_text(
        sock, board, "GET_PIPELINE_STATUS"))
    print("PIPELINE_AFTER", " ".join(
        f"{key}={value}" for key, value in pipeline.items()))
    if pipeline["core_id"] != 0x4D504633:
        raise RuntimeError(f"PL pipeline ID mismatch: {pipeline}")
    if (pipeline["filter_attempts"] != 12 or
            pipeline["filter_completions"] != 12 or
            pipeline["altitude_attempts"] != 6 or
            pipeline["altitude_completions"] != 6 or
            pipeline["failures"] != 0):
        raise RuntimeError(f"PL sparse pipeline did not complete: {pipeline}")

    profile = request_bulk(sock, board, "GET_MODEL_PROFILE", 9)
    if (len(profile) != 784 or
            struct.unpack_from("<I", profile)[0] != 0x50524631):
        raise RuntimeError("invalid board model profile")
    with open(args.profile_output, "wb") as stream:
        stream.write(profile)

    observations = []
    observe_until = time.monotonic() + 1.5
    while time.monotonic() < observe_until:
        now = time.monotonic()
        try:
            status = parse_status(request_text(
                sock, board, "GET_REALTIME_STATUS", 1.0))
        except TimeoutError:
            continue
        observations.append((now, status))
        time.sleep(0.08)
    if not observations or any(item[1]["active_frame"] !=
                               observations[0][1]["active_frame"]
                               for item in observations) or \
            observations[-1][1].get("playback") != "frozen":
        raise RuntimeError(f"generated H/D data set did not remain frozen: {observations}")
    if observations[-1][1]["vga_scan_frames"] <= observations[0][1]["vga_scan_frames"]:
        raise RuntimeError("VGA scanout frame counter did not advance")

    frame_count = args.duration * args.rate
    refresh_before = observations[-1][1]["vga_refreshes"]
    for index in range(frame_count):
        control(sock, board, 16, 0x6000 + index, struct.pack("<H", index))
        selected = parse_status(request_text(
            sock, board, "GET_REALTIME_STATUS", 1.0))
        if selected["active_frame"] != index:
            raise RuntimeError(f"manual frame selection failed: {selected}")
    refresh_after = parse_status(request_text(
        sock, board, "GET_REALTIME_STATUS", 1.0))["vga_refreshes"]
    if refresh_after < refresh_before + frame_count:
        raise RuntimeError("manual VGA refresh counter did not advance")

    hashes = set()
    valid = 0
    capture = bytearray()
    for index in range(frame_count):
        raw_frame = request_bulk(sock, board, f"GET_HD_FRAME {index}", 8)
        decoded = decode_hd_frame(raw_frame)
        snapshot, paths, time_us, model_hash, source, frames, values = decoded
        if snapshot != index or paths != 80 or frames != frame_count or source != 2:
            raise RuntimeError(f"bad H/D metadata at frame {index}: {decoded[:6]}")
        hashes.add(model_hash)
        capture += struct.pack("<I", len(raw_frame)) + raw_frame
        valid += sum(delay > 0.0 for _, _, delay in values)
        print(f"HD frame={index} time_us={time_us} valid={sum(delay > 0.0 for _, _, delay in values)} hash={model_hash:08x}")
    if len(hashes) != 1 or valid == 0:
        raise RuntimeError("invalid H/D frame set")
    with open(args.output, "wb") as stream:
        stream.write(capture)
    print(f"FROZEN_VGA_PASS manual_frames={frame_count} valid_paths={valid} model_hash={next(iter(hashes)):08x}")


if __name__ == "__main__":
    main()
