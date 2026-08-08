#!/usr/bin/env python3
"""Keep full verification for chunk 0; skip readback/CRC for later chunks."""

from pathlib import Path
import argparse
import hashlib
import re


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--start-part", type=int, default=0)
    args = parser.parse_args()
    lines = args.input.read_text(encoding="ascii").splitlines()
    disabled = 0
    output = []
    current_part = None
    for line in lines:
        if line.startswith("c003=setenv blkoff "):
            line = f"c003=setenv blkoff 0x{args.start_part * 0x10000:x}"
        match = re.match(r"c\d+=echo PART_(\d{3})_BEGIN$", line)
        if match:
            current_part = int(match.group(1))
        key = line.split("=", 1)[0]
        if current_part is not None and current_part < args.start_part and not match:
            line = f"{key}=true"
            disabled += 1
        elif current_part and re.match(r"c\d+=(if mmc read|crc32 |if test \$\{verifycrc\})", line):
            line = f"{key}=true"
            disabled += 1
        output.append(line)
    payload = ("\n".join(output) + "\n").encode("ascii")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(payload)
    print(f"FAST_ENV_READY bytes={len(payload)} disabled_checks={disabled} sha256={hashlib.sha256(payload).hexdigest().upper()}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
