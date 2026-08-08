#!/usr/bin/env python3
import concurrent.futures
import socket


def probe(index: int) -> str | None:
    address = f"192.168.1.{index}"
    with socket.socket() as sock:
        sock.settimeout(0.4)
        return address if sock.connect_ex((address, 22)) == 0 else None


with concurrent.futures.ThreadPoolExecutor(max_workers=64) as pool:
    print([address for address in pool.map(probe, range(1, 255)) if address])
