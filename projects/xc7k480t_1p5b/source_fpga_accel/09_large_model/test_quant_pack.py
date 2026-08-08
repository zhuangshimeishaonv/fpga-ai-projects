from __future__ import annotations

import tempfile
from pathlib import Path

import numpy as np
import torch

from export_quantized import pack_matrix
from model_layout import MODEL_BASE


def main() -> None:
    rows, cols = 7, 19
    padded_rows, padded_cols = 8, 32
    matrix = {
        "name": "test",
        "weight_offset": MODEL_BASE,
        "weight_bytes": padded_rows * padded_cols,
        "scale_offset": MODEL_BASE + padded_rows * padded_cols,
        "scale_bytes": rows * 4,
        "bias_offset": 0xFFFFFFFF,
        "bias_bytes": 0,
        "rows": rows,
        "cols": cols,
    }
    torch.manual_seed(20260719)
    weight = torch.randn(rows, cols) * 0.1

    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "packed.bin"
        with path.open("w+b") as handle:
            handle.truncate(matrix["weight_bytes"] + matrix["scale_bytes"])
            pack_matrix(handle, weight, matrix, row_chunk=4)
        raw = path.read_bytes()

    tiled = np.frombuffer(raw[: matrix["weight_bytes"]], dtype=np.int8).reshape(
        padded_rows // 4, padded_cols // 16, 4, 16
    )
    unpacked = tiled.transpose(0, 2, 1, 3).reshape(padded_rows, padded_cols)
    scales_q24 = np.frombuffer(
        raw[matrix["weight_bytes"] : matrix["weight_bytes"] + rows * 4], dtype="<u4"
    )
    reconstructed = (
        unpacked[:rows, :cols].astype(np.float32)
        * (scales_q24.astype(np.float32) / (1 << 24))[:, None]
    )
    error = np.max(np.abs(reconstructed - weight.numpy()))
    assert error < 0.003, error
    print(f"QUANT_PACK_MAX_ERROR={error:.8f}")
    print("QUANT_PACK_TEST_PASS")


if __name__ == "__main__":
    main()
