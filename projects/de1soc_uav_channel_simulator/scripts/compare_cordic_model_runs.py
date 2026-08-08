#!/usr/bin/env python3
"""Compare two packed 41x80 H/D model runs.

Raw H is reported without modification. A second metric removes only the
carrier phase implied by the measured delay delta. This distinguishes a
CORDIC coefficient error from a sub-sample delay perturbation:

    H_aligned = H_candidate * exp(-j*2*pi*fc*(D_candidate-D_reference))
"""

from __future__ import annotations

import argparse
from pathlib import Path

import numpy as np


SNAPSHOTS = 41
PATHS = 80


def load_run(directory: Path) -> tuple[np.ndarray, np.ndarray]:
    h_words = np.fromfile(
        directory / "integrated_model_h.bin", dtype="<f4"
    )
    d = np.fromfile(
        directory / "integrated_model_d.bin", dtype="<f4"
    )
    expected_h_words = SNAPSHOTS * PATHS * 2
    expected_d_words = SNAPSHOTS * PATHS
    if h_words.size != expected_h_words or d.size != expected_d_words:
        raise ValueError(
            f"unexpected packed sizes H={h_words.size}, D={d.size}"
        )
    h_words = h_words.reshape(SNAPSHOTS, PATHS, 2)
    h = h_words[:, :, 0] + 1j * h_words[:, :, 1]
    return h, d.reshape(SNAPSHOTS, PATHS)


def nmse_db(reference: np.ndarray, candidate: np.ndarray) -> float:
    error_power = np.sum(np.abs(candidate - reference) ** 2)
    signal_power = np.sum(np.abs(reference) ** 2)
    if error_power == 0:
        return float("-inf")
    return float(10.0 * np.log10(error_power / signal_power))


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("reference", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--carrier-hz", type=float, default=250e6)
    parser.add_argument("--sample-rate", type=float, default=100e6)
    args = parser.parse_args()

    h_ref, d_ref = load_run(args.reference)
    h_candidate, d_candidate = load_run(args.candidate)
    valid = (
        np.isfinite(h_ref)
        & np.isfinite(h_candidate)
        & (h_ref != 0)
        & (d_ref > 0)
        & (d_ref < 1)
    )
    if not np.any(valid):
        raise ValueError("no valid paths")

    delay_delta = d_candidate - d_ref
    aligned = h_candidate * np.exp(
        -1j * 2.0 * np.pi * args.carrier_hz * delay_delta
    )
    raw_nmse = nmse_db(h_ref[valid], h_candidate[valid])
    aligned_nmse = nmse_db(h_ref[valid], aligned[valid])
    max_delay_seconds = float(np.max(np.abs(delay_delta[valid])))
    max_delay_samples = max_delay_seconds * args.sample_rate

    print(f"valid_paths={int(np.count_nonzero(valid))}")
    print(f"raw_h_nmse_db={raw_nmse:.6f}")
    print(f"delay_aligned_h_nmse_db={aligned_nmse:.6f}")
    print(f"max_delay_error_seconds={max_delay_seconds:.12g}")
    print(f"max_delay_error_samples={max_delay_samples:.9g}")
    print(
        "path_mask_equal="
        f"{np.array_equal(h_ref != 0, h_candidate != 0)}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
