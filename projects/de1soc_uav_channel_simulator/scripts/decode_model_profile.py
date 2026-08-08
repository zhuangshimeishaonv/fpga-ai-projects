#!/usr/bin/env python3
"""Decode the no-UART timing trace emitted by the original Vitis model port."""

from __future__ import annotations

import argparse
import re
import struct
from pathlib import Path


def fnv1a(text: str) -> int:
    value = 2166136261
    for byte in text.encode("utf-8"):
        value ^= byte
        value = (value * 16777619) & 0xFFFFFFFF
    return value


def stage_messages(source: Path) -> dict[int, str]:
    text = source.read_text(encoding="utf-8", errors="replace")
    messages = re.findall(r'chdbg\("([^"]+)"\)', text)
    mapping = {fnv1a(message): message for message in messages}
    for message in re.findall(r'printf\("(CHDBG:[^"\\]*)', text):
        mapping[fnv1a(message)] = message
    return mapping


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("profile", type=Path)
    parser.add_argument(
        "--source",
        type=Path,
        default=Path("software/channel_model_port/uavground_port.c"),
    )
    args = parser.parse_args()
    raw = args.profile.read_bytes()
    words = struct.unpack(f"<{len(raw) // 4}I", raw)
    magic, count, frequency, _ = words[:4]
    if magic != 0x50524631 or count > 64 or frequency == 0:
        raise SystemExit("invalid model profile")
    names = stage_messages(args.source)
    previous = 0
    print(f"entries={count} frequency_hz={frequency}")
    for index in range(count):
        offset = 4 + index * 3
        tag, low, high = words[offset : offset + 3]
        tick = low | (high << 32)
        delta = tick - previous
        previous = tick
        name = names.get(tag, f"unknown_{tag:08x}")
        print(
            f"{index:02d} total_s={tick / frequency:10.6f} "
            f"delta_s={delta / frequency:10.6f} tag={tag:08X} {name}"
        )


if __name__ == "__main__":
    main()
