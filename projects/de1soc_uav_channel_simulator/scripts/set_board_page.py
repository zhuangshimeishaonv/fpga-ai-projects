#!/usr/bin/env python3
"""Select a DE1-SoC channel-runtime VGA page over the control UDP port."""

import argparse
import binascii
import socket
import struct


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("page", type=int, choices=range(7))
    parser.add_argument("--local-ip", default="192.168.10.1")
    parser.add_argument("--board-ip", default="192.168.10.2")
    parser.add_argument("--port", type=int, default=5005)
    args = parser.parse_args()

    payload = bytes((args.page,))
    sequence = 0x5000 + args.page
    header = struct.pack(
        "<4sHHHHI", b"UAVC", 1, 5, sequence, len(payload),
        binascii.crc32(payload) & 0xFFFFFFFF)
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind((args.local_ip, args.port))
    sock.settimeout(3.0)
    sock.sendto(header + payload, (args.board_ip, args.port))
    response, sender = sock.recvfrom(2048)
    if sender != (args.board_ip, args.port) or len(response) != 56 or \
            response[:4] != b"UAVR":
        raise SystemExit(f"invalid response from {sender}: {response!r}")
    version, command, returned_sequence, size, crc = struct.unpack_from(
        "<HHHHI", response, 4)
    body = response[16:]
    if (version, command, returned_sequence, size) != \
            (1, 5, sequence, len(body)) or \
            binascii.crc32(body) & 0xFFFFFFFF != crc:
        raise SystemExit("control response header or CRC mismatch")
    print(f"BOARD_PAGE_SET page={args.page}")


if __name__ == "__main__":
    main()
