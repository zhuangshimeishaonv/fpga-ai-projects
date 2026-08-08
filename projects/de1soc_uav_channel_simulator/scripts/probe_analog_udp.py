#!/usr/bin/env python3
"""Read and summarize the DE1-SoC ADC0/ADC1 capture over UDP."""

import argparse
import binascii
import socket
import struct
import time


BULK_MAGIC = 0x43485445
BULK_TYPE_ADC = 7
BULK_HEADER = struct.Struct("<IHHHHIHHIHHI")


def receive_capture(local_ip, board_ip, port, timeout):
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 * 1024 * 1024)
    sock.bind((local_ip, port))
    sock.settimeout(0.25)
    sock.sendto(b"GET_ADC_SAMPLES", (board_ip, port))
    packets = {}
    session = None
    packet_count = None
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            datagram, sender = sock.recvfrom(2048)
        except socket.timeout:
            if packet_count is not None and len(packets) == packet_count:
                break
            continue
        if sender != (board_ip, port) or len(datagram) < BULK_HEADER.size:
            continue
        fields = BULK_HEADER.unpack_from(datagram)
        (magic, version, packet_type, _reserved, header_bytes,
         packet_session, sequence, total, offset, length,
         _flags, expected_crc) = fields
        payload = datagram[header_bytes:]
        if (magic != BULK_MAGIC or version != 1 or
                packet_type != BULK_TYPE_ADC or header_bytes != 32 or
                len(payload) != length or
                binascii.crc32(payload) & 0xFFFFFFFF != expected_crc):
            continue
        if session is None:
            session = packet_session
            packet_count = total
        if packet_session != session or total != packet_count:
            continue
        packets[sequence] = (offset, payload)
        if len(packets) == packet_count:
            break
    sock.close()
    if packet_count is None:
        raise RuntimeError("No ADC bulk packets received")
    missing = sorted(set(range(packet_count)) - set(packets))
    if missing:
        raise RuntimeError(f"Missing ADC packets: {missing}")
    size = max(offset + len(payload) for offset, payload in packets.values())
    data = bytearray(size)
    for offset, payload in packets.values():
        data[offset:offset + len(payload)] = payload
    return bytes(data), packet_count


def summarize(data):
    if len(data) % 4:
        raise RuntimeError("ADC capture length is not word aligned")
    channels = {0: [], 1: []}
    for (word,) in struct.iter_unpack("<I", data):
        channel = (word >> 12) & 7
        if channel in channels:
            channels[channel].append(word & 0xFFF)
    for channel in (0, 1):
        values = channels[channel]
        if not values:
            print(f"ADC{channel} count=0")
            continue
        count = len(values)
        mean = sum(values) / count
        variance = sum((value - mean) ** 2 for value in values) / count
        recent = values[-16:]
        print(
            f"ADC{channel} count={count} min={min(values)} max={max(values)} "
            f"span={max(values)-min(values)} mean={mean:.2f} "
            f"std={variance ** 0.5:.2f} unique={len(set(values))} "
            f"recent={','.join(map(str, recent))}"
        )
    return channels


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--local-ip", default="192.168.10.1")
    parser.add_argument("--board-ip", default="192.168.10.2")
    parser.add_argument("--port", type=int, default=5005)
    parser.add_argument("--timeout", type=float, default=5.0)
    args = parser.parse_args()
    data, packets = receive_capture(
        args.local_ip, args.board_ip, args.port, args.timeout)
    print(f"ADC_CAPTURE bytes={len(data)} packets={packets}")
    channels = summarize(data)
    if not channels[0] or not channels[1]:
        raise SystemExit(2)


if __name__ == "__main__":
    main()
