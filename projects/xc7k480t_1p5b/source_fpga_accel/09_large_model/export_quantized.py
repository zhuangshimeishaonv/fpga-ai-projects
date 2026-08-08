from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import struct
from pathlib import Path
from typing import BinaryIO

import numpy as np
import torch
from peft import PeftModel
from transformers import AutoModelForCausalLM, AutoTokenizer

from model_layout import MODEL_BASE, ROPE_BASE, build_layout


ROOT = Path(__file__).resolve().parent
DEFAULT_MODEL = Path(r"E:\accelerator\qwen2g\model")
DEFAULT_ADAPTER = Path(r"E:\accelerator\qwen2g\lora\final_adapter")
DEFAULT_OUTPUT = Path(r"E:\accelerator\qwen2g\quantized")
METADATA_BYTES = 0x01000000
Q24 = 1 << 24
Q10 = 1 << 10
Q14 = 1 << 14
WEIGHT_SCALE_VALUE_BITS = 19
MAX_WEIGHT_SCALE_Q24 = (1 << WEIGHT_SCALE_VALUE_BITS) - 1


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--model-path", type=Path, default=DEFAULT_MODEL)
    parser.add_argument("--adapter", type=Path, default=DEFAULT_ADAPTER)
    parser.add_argument("--no-adapter", action="store_true")
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument("--device", choices=("cuda", "cpu"), default="cuda")
    parser.add_argument(
        "--layout",
        type=Path,
        default=None,
        help="Optional generated layout JSON; defaults to the validated 28-layer layout.",
    )
    return parser.parse_args()


def sha256_file(path: Path, chunk_bytes: int = 8 * 1024 * 1024) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while chunk := handle.read(chunk_bytes):
            digest.update(chunk)
    return digest.hexdigest()


def write_at(handle: BinaryIO, absolute_offset: int, data: bytes) -> None:
    handle.seek(absolute_offset - MODEL_BASE)
    handle.write(data)


def quantize_scale_q24(scale: torch.Tensor) -> np.ndarray:
    values = torch.round(scale.float() * Q24).to(torch.int64)
    maximum = int(values.max().item())
    if maximum > MAX_WEIGHT_SCALE_Q24:
        raise ValueError(
            f"weight scale Q0.24 value {maximum} exceeds the "
            f"{WEIGHT_SCALE_VALUE_BITS}-bit FPGA contract"
        )
    values.clamp_(1, MAX_WEIGHT_SCALE_Q24)
    return values.to(torch.int64).cpu().numpy().astype("<u4", copy=False)


def pack_matrix(
    handle: BinaryIO,
    weight: torch.Tensor,
    matrix: dict,
    row_chunk: int = 64,
) -> dict:
    rows, cols = matrix["rows"], matrix["cols"]
    if tuple(weight.shape) != (rows, cols):
        raise ValueError(
            f"{matrix['name']} shape mismatch: expected {(rows, cols)}, "
            f"got {tuple(weight.shape)}"
        )
    if row_chunk % 4:
        raise ValueError("row_chunk must be divisible by four")

    padded_cols = math.ceil(cols / 16) * 16
    k_tiles = padded_cols // 16
    all_scale_q24 = np.empty(rows, dtype="<u4")
    max_abs_error = 0.0

    for row_start in range(0, rows, row_chunk):
        row_end = min(rows, row_start + row_chunk)
        valid_rows = row_end - row_start
        padded_rows = math.ceil(valid_rows / 4) * 4
        chunk = weight[row_start:row_end].detach().float().cpu()
        scale = chunk.abs().amax(dim=1) / 127.0
        scale = torch.where(scale > 0, scale, torch.ones_like(scale) / Q24)
        quantized = torch.round(chunk / scale[:, None]).clamp_(-127, 127).to(torch.int8)
        reconstructed = quantized.float() * scale[:, None]
        max_abs_error = max(
            max_abs_error, float((chunk - reconstructed).abs().amax().item())
        )
        all_scale_q24[row_start:row_end] = quantize_scale_q24(scale)

        padded = torch.zeros((padded_rows, padded_cols), dtype=torch.int8)
        padded[:valid_rows, :cols] = quantized
        tiled = (
            padded.reshape(padded_rows // 4, 4, k_tiles, 16)
            .permute(0, 2, 1, 3)
            .contiguous()
            .numpy()
        )
        tile_offset = matrix["weight_offset"] + (row_start // 4) * k_tiles * 64
        write_at(handle, tile_offset, tiled.tobytes(order="C"))

    write_at(handle, matrix["scale_offset"], all_scale_q24.tobytes(order="C"))
    return {
        "name": matrix["name"],
        "rows": rows,
        "cols": cols,
        "weight_bytes": matrix["weight_bytes"],
        "scale_bytes": matrix["scale_bytes"],
        "max_abs_quantization_error": max_abs_error,
    }


def write_q10_bias(handle: BinaryIO, bias: torch.Tensor, matrix: dict) -> None:
    if not matrix["bias_bytes"]:
        raise ValueError(f"{matrix['name']} has no bias region")
    values = torch.round(bias.detach().float().cpu() * Q10).clamp_(-32768, 32767)
    packed = values.to(torch.int16).numpy().astype("<i2", copy=False)
    if packed.size != matrix["rows"]:
        raise ValueError(f"{matrix['name']} bias length mismatch")
    write_at(handle, matrix["bias_offset"], packed.tobytes(order="C"))


def write_q14_norm(handle: BinaryIO, weight: torch.Tensor, offset: int) -> None:
    values = torch.round(weight.detach().float().cpu() * Q14).clamp_(-32768, 32767)
    packed = values.to(torch.int16).numpy().astype("<i2", copy=False)
    write_at(handle, offset, packed.tobytes(order="C"))


def build_metadata(path: Path, layout: dict, rope_theta: float) -> None:
    constants = layout["constants"]
    with path.open("wb") as handle:
        handle.truncate(METADATA_BYTES)
        header = struct.pack(
            "<8s14I",
            b"QW2GINT8",
            1,
            constants["hidden_size"],
            constants["intermediate_size"],
            constants["num_layers"],
            constants["vocab_size"],
            12,
            constants["num_kv_heads"],
            constants["head_dim"],
            constants["context"],
            constants["model_base"],
            constants["model_used_end"],
            constants["key_cache_offset"],
            constants["value_cache_offset"],
            constants["command_base"],
        )
        handle.seek(0)
        handle.write(header)
        layout_json = json.dumps(layout, separators=(",", ":")).encode("ascii")
        if len(layout_json) > ROPE_BASE - 0x100:
            raise RuntimeError("layout JSON does not fit before the RoPE table")
        handle.seek(0x100)
        handle.write(struct.pack("<I", len(layout_json)))
        handle.write(layout_json)

        half_dim = constants["head_dim"] // 2
        positions = np.arange(constants["context"], dtype=np.float64)[:, None]
        dimensions = np.arange(half_dim, dtype=np.float64)[None, :]
        inv_freq = 1.0 / np.power(rope_theta, (2.0 * dimensions) / constants["head_dim"])
        angles = positions * inv_freq
        cosine = np.clip(np.rint(np.cos(angles) * 32768.0), -32768, 32767).astype("<i2")
        sine = np.clip(np.rint(np.sin(angles) * 32768.0), -32768, 32767).astype("<i2")
        packed = np.stack((cosine, sine), axis=-1)
        handle.seek(ROPE_BASE)
        handle.write(packed.tobytes(order="C"))


def model_components(model: torch.nn.Module):
    core = model.model
    return core.embed_tokens, core.layers, core.norm


def main() -> None:
    args = parse_args()
    layout = (
        json.loads(args.layout.resolve().read_text(encoding="ascii"))
        if args.layout
        else build_layout()
    )
    args.output.mkdir(parents=True, exist_ok=True)
    model_path = args.model_path.resolve()
    adapter_path = args.adapter.resolve()

    tokenizer = AutoTokenizer.from_pretrained(
        model_path, use_fast=True, local_files_only=True
    )
    if args.device == "cuda" and not torch.cuda.is_available():
        raise RuntimeError("--device cuda requested but CUDA is unavailable")
    device_map = {"": "cuda:0"} if args.device == "cuda" else {"": "cpu"}
    model = AutoModelForCausalLM.from_pretrained(
        model_path,
        dtype=torch.bfloat16,
        device_map=device_map,
        low_cpu_mem_usage=True,
        local_files_only=True,
    )
    adapter_used = not args.no_adapter
    if adapter_used:
        if not adapter_path.is_dir():
            raise FileNotFoundError(f"adapter not found: {adapter_path}")
        model = PeftModel.from_pretrained(model, adapter_path, is_trainable=False)
        model = model.merge_and_unload(progressbar=True)
    model.eval()

    embed_tokens, layers, final_norm = model_components(model)
    if len(layers) != len(layout["layers"]):
        raise ValueError("model layer count does not match the FPGA layout")

    model_bin = args.output / "model.bin"
    matrix_reports: list[dict] = []
    with model_bin.open("w+b") as handle:
        handle.truncate(layout["constants"]["model_bytes"])
        matrix_reports.append(
            pack_matrix(handle, embed_tokens.weight, layout["embedding"])
        )
        for layer_index, (layer, layer_layout) in enumerate(zip(layers, layout["layers"])):
            print(f"PACK_LAYER={layer_index}", flush=True)
            write_q14_norm(
                handle,
                layer.input_layernorm.weight,
                layer_layout["attn_norm_offset"],
            )
            qkv_weight = torch.cat(
                (
                    layer.self_attn.q_proj.weight,
                    layer.self_attn.k_proj.weight,
                    layer.self_attn.v_proj.weight,
                ),
                dim=0,
            )
            qkv_bias = torch.cat(
                (
                    layer.self_attn.q_proj.bias,
                    layer.self_attn.k_proj.bias,
                    layer.self_attn.v_proj.bias,
                ),
                dim=0,
            )
            matrix_reports.append(pack_matrix(handle, qkv_weight, layer_layout["qkv"]))
            write_q10_bias(handle, qkv_bias, layer_layout["qkv"])
            matrix_reports.append(
                pack_matrix(handle, layer.self_attn.o_proj.weight, layer_layout["o"])
            )
            write_q14_norm(
                handle,
                layer.post_attention_layernorm.weight,
                layer_layout["ffn_norm_offset"],
            )
            gate_up_weight = torch.cat(
                (layer.mlp.gate_proj.weight, layer.mlp.up_proj.weight), dim=0
            )
            matrix_reports.append(
                pack_matrix(handle, gate_up_weight, layer_layout["gate_up"])
            )
            matrix_reports.append(
                pack_matrix(handle, layer.mlp.down_proj.weight, layer_layout["down"])
            )
            del qkv_weight, qkv_bias, gate_up_weight
        write_q14_norm(handle, final_norm.weight, layout["final_norm_offset"])

    metadata_bin = args.output / "metadata.bin"
    build_metadata(metadata_bin, layout, float(model.config.rope_theta))
    tokenizer.save_pretrained(args.output / "tokenizer")
    manifest = {
        "format": "qwen2g_int8_export_v1",
        "base_model": str(model_path),
        "adapter": str(adapter_path) if adapter_used else None,
        "model_bytes": model_bin.stat().st_size,
        "metadata_bytes": metadata_bin.stat().st_size,
        "model_sha256": sha256_file(model_bin),
        "metadata_sha256": sha256_file(metadata_bin),
        "load_segments": [
            {
                "name": "metadata",
                "file": metadata_bin.name,
                "address": 0,
                "bytes": metadata_bin.stat().st_size,
            },
            {
                "name": "model",
                "file": model_bin.name,
                "address": layout["constants"]["model_base"],
                "bytes": model_bin.stat().st_size,
            },
        ],
        "layout": layout,
        "matrices": matrix_reports,
    }
    (args.output / "manifest.json").write_text(
        json.dumps(manifest, indent=2), encoding="ascii"
    )
    print(f"MODEL_BIN={model_bin}")
    print(f"MODEL_SHA256={manifest['model_sha256']}")
    print(f"METADATA_BIN={metadata_bin}")
    print(f"METADATA_SHA256={manifest['metadata_sha256']}")
    print("QWEN_2G_EXPORT_PASS")


if __name__ == "__main__":
    os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")
    main()
