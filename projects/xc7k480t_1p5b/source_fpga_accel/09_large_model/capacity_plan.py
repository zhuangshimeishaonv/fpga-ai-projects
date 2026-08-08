from __future__ import annotations

import json
from pathlib import Path

from model_layout import (
    ACTIVATION_BASE,
    COMMAND_BASE,
    KV_BASE,
    MODEL_BASE,
    MODEL_END,
    build_layout,
)


ROOT = Path(__file__).resolve().parent
DDR_BYTES = 0x80000000


def align_up(value: int, alignment: int) -> int:
    return (value + alignment - 1) // alignment * alignment


def as_int(value: int | str) -> int:
    return int(value, 0) if isinstance(value, str) else int(value)


def matrices(layout: dict):
    yield layout["embedding"]
    for layer in layout["layers"]:
        yield layer["qkv"]
        yield layer["o"]
        yield layer["gate_up"]
        yield layer["down"]


def main() -> None:
    target = json.loads((ROOT / "target.json").read_text(encoding="utf-8"))
    model = target["model"]
    layout = build_layout()
    constants = layout["constants"]
    expected = {
        "hidden_size": constants["hidden_size"],
        "intermediate_size": constants["intermediate_size"],
        "num_hidden_layers": constants["num_layers"],
        "vocab_size": constants["vocab_size"],
        "num_key_value_heads": constants["num_kv_heads"],
        "head_dim": constants["head_dim"],
        "hardware_context": constants["context"],
    }
    for name, value in expected.items():
        if int(model[name]) != value:
            raise ValueError(f"target {name} differs from model_layout.py")

    packed_matrices = list(matrices(layout))
    matrix_weight_bytes = sum(int(matrix["weight_bytes"]) for matrix in packed_matrices)
    scale_bytes = sum(int(matrix["scale_bytes"]) for matrix in packed_matrices)
    qkv_bias_bytes = sum(int(matrix["bias_bytes"]) for matrix in packed_matrices)
    norm_bytes = (2 * constants["num_layers"] + 1) * constants["hidden_size"] * 2
    packed_model_bytes = constants["model_bytes"]
    kv_bytes = 2 * constants["kv_tensor_bytes"]

    regions = target["ddr"]["regions"]
    ddr_base = as_int(target["ddr"]["base"])
    ddr_size = as_int(target["ddr"]["size"])
    cursor = ddr_base
    for region in regions:
        base = as_int(region["base"])
        size = as_int(region["size"])
        if base != cursor:
            raise ValueError(f"DDR gap or overlap before {region['name']}: 0x{cursor:x} != 0x{base:x}")
        cursor = base + size
    if cursor != ddr_base + ddr_size:
        raise ValueError("DDR regions do not exactly cover the 2 GiB C0 window")

    if ddr_base != 0 or ddr_size != DDR_BYTES:
        raise ValueError("target DDR window must be exactly 0x00000000-0x7fffffff")
    model_budget = MODEL_END - MODEL_BASE
    kv_budget = ACTIVATION_BASE - KV_BASE
    if packed_model_bytes > model_budget:
        raise ValueError("packed model exceeds model region")
    if kv_bytes > kv_budget:
        raise ValueError("KV cache exceeds KV region")

    report = {
        "format": "xc7k480t_qwen_capacity_report_v1",
        "matrix_weight_bytes": matrix_weight_bytes,
        "scale_bytes": scale_bytes,
        "qkv_bias_bytes": qkv_bias_bytes,
        "norm_bytes": norm_bytes,
        "packed_model_bytes": packed_model_bytes,
        "model_region_bytes": model_budget,
        "model_headroom_bytes": model_budget - packed_model_bytes,
        "kv_cache_bytes": kv_bytes,
        "kv_region_bytes": kv_budget,
        "kv_headroom_bytes": kv_budget - kv_bytes,
        "metadata_bytes": MODEL_BASE,
        "model_metadata_kv_bytes": MODEL_BASE + packed_model_bytes + kv_bytes,
        "activation_workspace_bytes": COMMAND_BASE - ACTIVATION_BASE,
        "command_results_bytes": 0x01000000,
        "staging_bytes": DDR_BYTES - 0x7A000000,
        "ddr_bytes": ddr_size,
    }
    output = ROOT / "capacity_report.json"
    output.write_text(json.dumps(report, indent=2), encoding="utf-8")
    print(json.dumps(report, indent=2))
    print(f"CAPACITY_PLAN_PASS output={output}")


if __name__ == "__main__":
    main()
