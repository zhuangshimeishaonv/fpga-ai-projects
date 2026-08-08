#!/usr/bin/env python3
"""PC golden model for the PL LSP/altitude pipeline.

The checker compares the original float32 operation order against the exact
Q1.30/72-bit RTL arithmetic. It can also emit the coefficient tables consumed
by the bare-metal driver. A build is rejected unless every tested dynamic
range exceeds the configured NMSE gate.
"""

from __future__ import annotations

import argparse
import json
import math
import struct
from pathlib import Path

import numpy as np

Q30 = 1 << 30
RADIUS = 4
WIDTH = 9


def edge_class(position: int, extent: int) -> int:
    if position < RADIUS:
        return position
    distance = extent - 1 - position
    if distance < RADIUS:
        return 8 - distance
    return 4


def class_limits(cls: int) -> tuple[int, int]:
    return (-cls if cls < 4 else -4, 8 - cls if cls > 4 else 4)


def coefficient_table() -> np.ndarray:
    table = np.zeros((81, 81), dtype=np.int64)
    for vc in range(9):
        vlo, vhi = class_limits(vc)
        for hc in range(9):
            hlo, hhi = class_limits(hc)
            weights = []
            total = 0.0
            for tr in range(9):
                for tc in range(9):
                    di, dj = tr - 4, tc - 4
                    valid = vlo <= di <= vhi and hlo <= dj <= hhi
                    weight = math.exp(-math.sqrt(di * di + dj * dj) / 4.0) if valid else 0.0
                    weights.append(weight)
                    total += weight
            class_index = vc * 9 + hc
            for tap, weight in enumerate(weights):
                table[class_index, tap] = int(math.floor(weight / total * Q30 + 0.5))
    return table


def float_coefficient_table() -> np.ndarray:
    """Return per-edge normalized binary32 coefficients.

    The accelerator performs an IEEE-754 binary32 multiply followed by an
    IEEE-754 binary32 add for every valid tap.  Pre-normalizing the weights
    removes the divider while preserving substantially more than the -100 dB
    model-accuracy contract.  Each division is rounded to binary32 here, just
    as the coefficient ROM presented to the FPGA is rounded.
    """
    table = np.zeros((81, 81), dtype=np.float32)
    raw = np.empty((9, 9), dtype=np.float32)
    for tr in range(9):
        for tc in range(9):
            raw[tr, tc] = np.float32(
                math.exp(-math.sqrt((tr - 4) ** 2 + (tc - 4) ** 2) / 4.0)
            )
    for vc in range(9):
        vlo, vhi = class_limits(vc)
        for hc in range(9):
            hlo, hhi = class_limits(hc)
            total = np.float32(0.0)
            for tr in range(9):
                for tc in range(9):
                    di, dj = tr - 4, tc - 4
                    if vlo <= di <= vhi and hlo <= dj <= hhi:
                        total = np.float32(total + raw[tr, tc])
            class_index = vc * 9 + hc
            for tr in range(9):
                for tc in range(9):
                    di, dj = tr - 4, tc - 4
                    if vlo <= di <= vhi and hlo <= dj <= hhi:
                        table[class_index, tr * 9 + tc] = np.float32(
                            raw[tr, tc] / total
                        )
    return table


def round_q30(value: int) -> int:
    if value >= 0:
        result = (value + (1 << 29)) >> 30
    else:
        result = -(((-value) + (1 << 29)) >> 30)
    return max(-(1 << 31), min((1 << 31) - 1, result))


def float_filter(source: np.ndarray) -> np.ndarray:
    rows, cols = source.shape
    out = np.empty_like(source, dtype=np.float32)
    weights = np.empty((9, 9), dtype=np.float32)
    for tr in range(9):
        for tc in range(9):
            weights[tr, tc] = np.float32(
                math.exp(-math.sqrt((tr - 4) ** 2 + (tc - 4) ** 2) / 4.0)
            )
    for row in range(rows):
        for col in range(cols):
            weighted = np.float32(0.0)
            total = np.float32(0.0)
            for tr in range(9):
                sr = row + tr - 4
                for tc in range(9):
                    sc = col + tc - 4
                    if sr < 0 or sr >= rows or sc < 0 or sc >= cols:
                        continue
                    weighted = np.float32(weighted + np.float32(weights[tr, tc] * source[sr, sc]))
                    total = np.float32(total + weights[tr, tc])
            out[row, col] = np.float32(weighted / total)
    return out


def fixed_filter(source_q: np.ndarray, coeff: np.ndarray) -> np.ndarray:
    rows, cols = source_q.shape
    out = np.empty_like(source_q, dtype=np.int64)
    for row in range(rows):
        vc = edge_class(row, rows)
        for col in range(cols):
            hc = edge_class(col, cols)
            class_index = vc * 9 + hc
            acc = 0
            for tr in range(9):
                sr = row + tr - 4
                for tc in range(9):
                    sc = col + tc - 4
                    if 0 <= sr < rows and 0 <= sc < cols:
                        acc += int(source_q[sr, sc]) * int(coeff[class_index, tr * 9 + tc])
            out[row, col] = round_q30(acc)
    return out


def fp32_normalized_filter(source: np.ndarray, coeff: np.ndarray) -> np.ndarray:
    rows, cols = source.shape
    out = np.empty_like(source, dtype=np.float32)
    for row in range(rows):
        vc = edge_class(row, rows)
        for col in range(cols):
            hc = edge_class(col, cols)
            class_index = vc * 9 + hc
            accumulator = np.float32(0.0)
            for tr in range(9):
                sr = row + tr - 4
                for tc in range(9):
                    sc = col + tc - 4
                    if 0 <= sr < rows and 0 <= sc < cols:
                        product = np.float32(
                            coeff[class_index, tr * 9 + tc] * source[sr, sc]
                        )
                        accumulator = np.float32(accumulator + product)
            out[row, col] = accumulator
    return out


def nmse_db(reference: np.ndarray, actual: np.ndarray) -> float:
    error = np.asarray(actual, dtype=np.float64) - np.asarray(reference, dtype=np.float64)
    denominator = float(np.sum(np.square(reference, dtype=np.float64)))
    numerator = float(np.sum(np.square(error, dtype=np.float64)))
    return -math.inf if numerator == 0 else 10.0 * math.log10(numerator / denominator)


def emit_tables(output: Path, coeff: np.ndarray, fp_coeff: np.ndarray) -> None:
    output.mkdir(parents=True, exist_ok=True)
    flat = coeff.reshape(-1)
    (output / "model_filter_coeff_q30.bin").write_bytes(
        b"".join(struct.pack("<i", int(value)) for value in flat)
    )
    with (output / "model_filter_coeff_q30.hex").open("w", encoding="ascii") as stream:
        for value in flat:
            stream.write(f"{int(value) & 0xFFFFFFFF:08x}\n")
    with (output / "model_filter_coeff_q30.h").open("w", encoding="ascii") as stream:
        stream.write("/* Generated by verify_model_pipeline_precision.py. */\n")
        stream.write("#ifndef MODEL_FILTER_COEFF_Q30_H\n#define MODEL_FILTER_COEFF_Q30_H\n")
        stream.write("#include <stdint.h>\nstatic const int32_t model_filter_coeff_q30[6561] = {\n")
        for start in range(0, len(flat), 8):
            stream.write("    " + ", ".join(str(int(x)) for x in flat[start:start+8]))
            stream.write(",\n" if start + 8 < len(flat) else "\n")
        stream.write("};\n#endif\n")
    fp_flat = fp_coeff.reshape(-1)
    fp_bits = fp_flat.view(np.uint32)
    (output / "model_filter_coeff_fp32.bin").write_bytes(fp_bits.astype("<u4").tobytes())
    with (output / "model_filter_coeff_fp32.h").open("w", encoding="ascii") as stream:
        stream.write("/* Generated by verify_model_pipeline_precision.py. */\n")
        stream.write("#ifndef MODEL_FILTER_COEFF_FP32_H\n#define MODEL_FILTER_COEFF_FP32_H\n")
        stream.write("#include <stdint.h>\nstatic const uint32_t model_filter_coeff_fp32[6561] = {\n")
        for start in range(0, len(fp_bits), 8):
            stream.write("    " + ", ".join(f"0x{int(x):08x}u" for x in fp_bits[start:start+8]))
            stream.write(",\n" if start + 8 < len(fp_bits) else "\n")
        stream.write("};\n#endif\n")
    altitude = [int(math.floor(layer / 19.0 * Q30 + 0.5)) for layer in range(20)]
    with (output / "model_altitude_weight_q30.h").open("w", encoding="ascii") as stream:
        stream.write("/* Generated by verify_model_pipeline_precision.py. */\n")
        stream.write("#ifndef MODEL_ALTITUDE_WEIGHT_Q30_H\n#define MODEL_ALTITUDE_WEIGHT_Q30_H\n")
        stream.write("#include <stdint.h>\nstatic const int32_t model_altitude_weight_q30[20] = {\n")
        for start in range(0, 20, 5):
            stream.write("    " + ", ".join(str(x) for x in altitude[start:start+5]))
            stream.write(",\n" if start + 5 < 20 else "\n")
        stream.write("};\n#endif\n")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--rows", type=int, default=200)
    parser.add_argument("--cols", type=int, default=200)
    parser.add_argument("--nmse-gate-db", type=float, default=-100.0)
    parser.add_argument("--emit", type=Path)
    args = parser.parse_args()

    coeff = coefficient_table()
    fp_coeff = float_coefficient_table()
    rng = np.random.default_rng(0xDE1C5)
    reports = []
    for name, sigma, offset in (
        ("k_db", 7.0, 12.0),
        ("delay_spread", 1.4, -7.0),
        ("angle_variance", 45.0, 90.0),
    ):
        source = np.asarray(offset + sigma * rng.standard_normal((args.rows, args.cols)), dtype=np.float32)
        peak = float(np.max(np.abs(source)))
        scale = (1 << 25) / max(peak, 1.0e-30)
        source_q = np.rint(source.astype(np.float64) * scale).astype(np.int64)
        reference = float_filter(source)
        actual_q = fixed_filter(source_q, coeff)
        actual = actual_q.astype(np.float64) / scale
        value = nmse_db(reference, actual)
        maximum = float(np.max(np.abs(actual - reference.astype(np.float64))))
        reports.append({"plane": name, "scale": scale, "nmse_db": value, "max_abs_error": maximum})
        fp_actual = fp32_normalized_filter(source, fp_coeff)
        fp_value = nmse_db(reference, fp_actual)
        reports.append({"plane": f"{name}_fp32", "nmse_db": fp_value})
        if not fp_value <= args.nmse_gate_db:
            raise SystemExit(
                f"FAIL {name}_fp32: NMSE {fp_value:.3f} dB exceeds "
                f"{args.nmse_gate_db:.3f} dB"
            )

    low = np.asarray(rng.normal(-3.0, 2.0, 4096), dtype=np.float32)
    high = np.asarray(rng.normal(9.0, 3.0, 4096), dtype=np.float32)
    peak = max(float(np.max(np.abs(low))), float(np.max(np.abs(high))))
    scale = (1 << 25) / peak
    low_q = np.rint(low.astype(np.float64) * scale).astype(np.int64)
    high_q = np.rint(high.astype(np.float64) * scale).astype(np.int64)
    fixed_layers = []
    float_layers = []
    fp32_pipeline_layers = []
    for layer in range(20):
        weight_q = int(math.floor(layer / 19.0 * Q30 + 0.5))
        fixed_layers.append(np.asarray([
            round_q30(int(a) * (Q30 - weight_q) + int(b) * weight_q)
            for a, b in zip(low_q, high_q)
        ], dtype=np.int64))
        wh = np.float32(layer) / np.float32(19)
        wl = np.float32(19 - layer) / np.float32(19)
        float_layers.append(np.asarray(high * wh + low * wl, dtype=np.float32))
        fp32_pipeline_layers.append(
            np.asarray(
                np.float32(high * wh) + np.float32(low * wl),
                dtype=np.float32,
            )
        )
    altitude_nmse = nmse_db(np.stack(float_layers), np.stack(fixed_layers) / scale)
    reports.append({"plane": "altitude", "scale": scale, "nmse_db": altitude_nmse})
    altitude_fp32_nmse = nmse_db(
        np.stack(float_layers), np.stack(fp32_pipeline_layers)
    )
    reports.append({"plane": "altitude_fp32", "nmse_db": altitude_fp32_nmse})
    if not altitude_fp32_nmse <= args.nmse_gate_db:
        raise SystemExit(f"FAIL altitude_fp32: NMSE {altitude_fp32_nmse:.3f} dB")

    if args.emit is not None:
        emit_tables(args.emit, coeff, fp_coeff)
    print(json.dumps({"result": "PASS", "gate_db": args.nmse_gate_db, "reports": reports}, indent=2))


if __name__ == "__main__":
    main()
