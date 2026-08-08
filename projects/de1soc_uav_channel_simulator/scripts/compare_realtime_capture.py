#!/usr/bin/env python3
"""Compare captured board H/D frames with the same PC/MATLAB model port."""

import argparse
import math
import struct


def read_board(path):
    triples = []
    with open(path, "rb") as stream:
        for expected_snapshot in range(8):
            (size,) = struct.unpack("<I", stream.read(4))
            frame = stream.read(size)
            magic, version, header_bytes, _, snapshot, paths = struct.unpack_from(
                "<IHHIHH", frame)
            if (magic, version, header_bytes, snapshot, paths) != (
                    0x31464448, 1, 32, expected_snapshot, 80):
                raise RuntimeError("bad board capture")
            triples.extend(struct.iter_unpack("<fff", frame[32:]))
        if stream.read(1):
            raise RuntimeError("trailing board capture data")
    return triples


def read_pc(path):
    with open(path, "rb") as stream:
        data = stream.read()
    if len(data) != 8 * 80 * 12:
        raise RuntimeError(f"bad PC reference size {len(data)}")
    return list(struct.iter_unpack("<fff", data))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("board")
    parser.add_argument("pc")
    args = parser.parse_args()
    board = read_board(args.board)
    pc = read_pc(args.pc)
    error_power = 0.0
    reference_power = 0.0
    max_d_samples = 0.0
    mask_mismatches = 0
    for (br, bi, bd), (pr, pi, pd) in zip(board, pc):
        error_power += (br - pr) ** 2 + (bi - pi) ** 2
        reference_power += pr ** 2 + pi ** 2
        max_d_samples = max(max_d_samples, abs(bd - pd) * 1.0e8)
        mask_mismatches += ((bd > 0.0) != (pd > 0.0))
    nmse_db = 10.0 * math.log10(error_power / reference_power) \
        if error_power else float("-inf")
    print(f"REALTIME_BOARD_PC_COMPARE H_NMSE_DB={nmse_db:.9f} "
          f"D_MAX_SAMPLES={max_d_samples:.9f} "
          f"MASK_MISMATCHES={mask_mismatches}")
    if nmse_db > -100.0 or max_d_samples > 0.5 or mask_mismatches:
        raise SystemExit(1)
    print("REALTIME_BOARD_PC_COMPARE_PASS")


if __name__ == "__main__":
    main()
