from __future__ import annotations

import argparse
import hashlib
import json
import math
from pathlib import Path
from typing import Iterator

import numpy as np
import torch
from peft import PeftModel
from transformers import AutoModelForCausalLM

from model_layout import MODEL_BASE, build_layout


DEFAULT_EXPORT = Path(r"E:\accelerator\qwen2g\quantized")
DEFAULT_REPORT = DEFAULT_EXPORT / "verification.json"
Q24 = 1 << 24
WEIGHT_SCALE_VALUE_BITS = 19
MAX_WEIGHT_SCALE_Q24 = (1 << WEIGHT_SCALE_VALUE_BITS) - 1


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--export", type=Path, default=DEFAULT_EXPORT)
    parser.add_argument("--report", type=Path, default=DEFAULT_REPORT)
    parser.add_argument("--device", choices=("cuda", "cpu"), default="cuda")
    return parser.parse_args()


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while chunk := handle.read(8 * 1024 * 1024):
            digest.update(chunk)
    return digest.hexdigest()


def layout_matrices(layout: dict) -> Iterator[dict]:
    yield layout["embedding"]
    for layer in layout["layers"]:
        yield layer["qkv"]
        yield layer["o"]
        yield layer["gate_up"]
        yield layer["down"]


def source_matrices(model: torch.nn.Module) -> Iterator[tuple[str, torch.Tensor]]:
    core = model.model
    yield "embedding", core.embed_tokens.weight
    for index, layer in enumerate(core.layers):
        yield f"layers.{index}.qkv", torch.cat(
            (
                layer.self_attn.q_proj.weight,
                layer.self_attn.k_proj.weight,
                layer.self_attn.v_proj.weight,
            ),
            dim=0,
        )
        yield f"layers.{index}.o", layer.self_attn.o_proj.weight
        yield f"layers.{index}.gate_up", torch.cat(
            (layer.mlp.gate_proj.weight, layer.mlp.up_proj.weight), dim=0
        )
        yield f"layers.{index}.down", layer.mlp.down_proj.weight


def unpack_row(model_bytes: np.memmap, matrix: dict, row: int) -> np.ndarray:
    cols = int(matrix["cols"])
    padded_cols = math.ceil(cols / 16) * 16
    k_tiles = padded_cols // 16
    row_tile = row // 4
    row_lane = row % 4
    base = int(matrix["weight_offset"]) - MODEL_BASE
    pieces = []
    for k_tile in range(k_tiles):
        offset = base + (row_tile * k_tiles + k_tile) * 64 + row_lane * 16
        pieces.append(np.asarray(model_bytes[offset : offset + 16], dtype=np.int8))
    return np.concatenate(pieces)[:cols]


def main() -> None:
    args = parse_args()
    export_dir = args.export.resolve()
    manifest_path = export_dir / "manifest.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    layout = build_layout()
    if manifest["layout"] != layout:
        raise RuntimeError("manifest layout differs from the generated hardware layout")

    model_path = export_dir / "model.bin"
    metadata_path = export_dir / "metadata.bin"
    if model_path.stat().st_size != layout["constants"]["model_bytes"]:
        raise RuntimeError("model.bin length does not match the DDR layout")
    if metadata_path.stat().st_size != MODEL_BASE:
        raise RuntimeError("metadata.bin must exactly fill the metadata region")
    model_hash = sha256(model_path)
    metadata_hash = sha256(metadata_path)
    if model_hash != manifest["model_sha256"]:
        raise RuntimeError("model.bin SHA256 mismatch")
    if metadata_hash != manifest["metadata_sha256"]:
        raise RuntimeError("metadata.bin SHA256 mismatch")

    expected_segments = [
        {"name": "metadata", "file": "metadata.bin", "address": 0, "bytes": MODEL_BASE},
        {
            "name": "model",
            "file": "model.bin",
            "address": MODEL_BASE,
            "bytes": layout["constants"]["model_bytes"],
        },
    ]
    if manifest["load_segments"] != expected_segments:
        raise RuntimeError("load segment addresses do not match the FPGA contract")

    matrices = list(layout_matrices(layout))
    if len(matrices) != 113 or len(manifest["matrices"]) != 113:
        raise RuntimeError("expected exactly 113 packed matrices")
    previous_end = 0
    for matrix in matrices:
        weight_begin = int(matrix["weight_offset"]) - MODEL_BASE
        weight_end = weight_begin + int(matrix["weight_bytes"])
        scale_begin = int(matrix["scale_offset"]) - MODEL_BASE
        scale_end = scale_begin + int(matrix["scale_bytes"])
        if weight_begin < previous_end or scale_begin < weight_end or scale_end > model_path.stat().st_size:
            raise RuntimeError(f"invalid or overlapping region for {matrix['name']}")
        previous_end = scale_end
        if int(matrix["bias_bytes"]):
            bias_begin = int(matrix["bias_offset"]) - MODEL_BASE
            bias_end = bias_begin + int(matrix["bias_bytes"])
            if bias_begin < previous_end or bias_end > model_path.stat().st_size:
                raise RuntimeError(f"invalid bias region for {matrix['name']}")
            previous_end = bias_end

    if args.device == "cuda" and not torch.cuda.is_available():
        raise RuntimeError("CUDA requested but unavailable")
    device_map = {"": "cuda:0"} if args.device == "cuda" else {"": "cpu"}
    base_model = Path(manifest["base_model"])
    adapter = Path(manifest["adapter"])
    model = AutoModelForCausalLM.from_pretrained(
        base_model,
        dtype=torch.bfloat16,
        device_map=device_map,
        low_cpu_mem_usage=True,
        local_files_only=True,
    )
    model = PeftModel.from_pretrained(model, adapter, is_trainable=False)
    model = model.merge_and_unload(progressbar=False).eval()

    packed = np.memmap(model_path, dtype=np.int8, mode="r")
    reports: list[dict[str, object]] = []
    maximum_reconstruction_error = 0.0
    for matrix, (source_name, source_weight) in zip(matrices, source_matrices(model)):
        if matrix["name"] != source_name:
            raise RuntimeError(f"source order mismatch: {matrix['name']} != {source_name}")
        rows = int(matrix["rows"])
        sampled_rows = sorted({0, rows // 2, rows - 1})
        scale_offset = int(matrix["scale_offset"]) - MODEL_BASE
        scales_q24 = np.memmap(
            model_path,
            dtype="<u4",
            mode="r",
            offset=scale_offset,
            shape=(rows,),
        )
        matrix_error = 0.0
        for row in sampled_rows:
            source = source_weight[row].detach().float().cpu().numpy()
            full_scale = max(float(np.max(np.abs(source))) / 127.0, 1.0 / Q24)
            expected_scale_q24 = max(1, int(np.rint(full_scale * Q24)))
            if expected_scale_q24 > MAX_WEIGHT_SCALE_Q24:
                raise RuntimeError(
                    f"scale exceeds {WEIGHT_SCALE_VALUE_BITS}-bit FPGA contract "
                    f"for {source_name} row {row}: {expected_scale_q24}"
                )
            actual_scale_q24 = int(scales_q24[row])
            if actual_scale_q24 != expected_scale_q24:
                raise RuntimeError(
                    f"scale mismatch {source_name} row {row}: "
                    f"{actual_scale_q24} != {expected_scale_q24}"
                )
            expected_q = np.clip(np.rint(source / full_scale), -127, 127).astype(np.int8)
            actual_q = unpack_row(packed, matrix, row)
            if not np.array_equal(actual_q, expected_q):
                mismatch = int(np.flatnonzero(actual_q != expected_q)[0])
                raise RuntimeError(
                    f"packed weight mismatch {source_name} row {row} col {mismatch}"
                )
            reconstructed = actual_q.astype(np.float32) * (actual_scale_q24 / Q24)
            error = float(np.max(np.abs(reconstructed - source)))
            matrix_error = max(matrix_error, error)
            maximum_reconstruction_error = max(maximum_reconstruction_error, error)
        reports.append(
            {
                "name": source_name,
                "sampled_rows": sampled_rows,
                "max_abs_reconstruction_error": matrix_error,
            }
        )
        print(f"VERIFY_MATRIX={source_name}", flush=True)

    report = {
        "format": "qwen2g_quantized_verification_v1",
        "status": "pass",
        "model_sha256": model_hash,
        "metadata_sha256": metadata_hash,
        "model_bytes": model_path.stat().st_size,
        "metadata_bytes": metadata_path.stat().st_size,
        "matrix_count": len(matrices),
        "sampled_row_count": sum(len(item["sampled_rows"]) for item in reports),
        "maximum_sampled_reconstruction_error": maximum_reconstruction_error,
        "matrices": reports,
    }
    args.report.write_text(json.dumps(report, indent=2), encoding="utf-8")
    print(f"VERIFICATION_REPORT={args.report}")
    print(f"MAX_SAMPLED_ERROR={maximum_reconstruction_error:.9f}")
    print("QWEN_2G_QUANTIZED_VERIFY_PASS")


if __name__ == "__main__":
    main()
