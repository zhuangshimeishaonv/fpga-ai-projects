from __future__ import annotations

import argparse
import json
from dataclasses import asdict, dataclass
from pathlib import Path


ROOT = Path(__file__).resolve().parent
HLS_HEADER = ROOT.parent / "08_full_fpga" / "src" / "qwen2g_layout.h"

MODEL_BASE = 0x01000000
MODEL_END = 0x61000000
ROPE_BASE = 0x00010000
ROPE_BYTES = 4096 * 64 * 4
KV_BASE = 0x61000000
ACTIVATION_BASE = 0x70000000
COMMAND_BASE = 0x79000000

HIDDEN = 1536
INTERMEDIATE = 8960
LAYERS = 28
VOCAB = 151936
Q_ROWS = 1536
KV_ROWS = 256
QKV_ROWS = Q_ROWS + 2 * KV_ROWS
GATE_UP_ROWS = 2 * INTERMEDIATE
CONTEXT = 4096
KV_HEADS = 2
HEAD_DIM = 128
KV_LANES = 16
KV_WORD_BYTES = 64


def align(value: int, alignment: int = 64) -> int:
    return (value + alignment - 1) // alignment * alignment


@dataclass(frozen=True)
class MatrixLayout:
    name: str
    weight_offset: int
    weight_bytes: int
    scale_offset: int
    scale_bytes: int
    bias_offset: int
    bias_bytes: int
    rows: int
    cols: int


@dataclass(frozen=True)
class LayerLayout:
    layer: int
    attn_norm_offset: int
    qkv: MatrixLayout
    o: MatrixLayout
    ffn_norm_offset: int
    gate_up: MatrixLayout
    down: MatrixLayout


class Allocator:
    def __init__(self, start: int) -> None:
        self.cursor = start

    def reserve(self, size: int) -> tuple[int, int]:
        offset = align(self.cursor)
        padded = align(size)
        self.cursor = offset + padded
        return offset, padded

    def matrix(self, name: str, rows: int, cols: int, bias: bool = False) -> MatrixLayout:
        padded_rows = align(rows, 4)
        padded_cols = align(cols, 16)
        weight_offset, weight_bytes = self.reserve(padded_rows * padded_cols)
        scale_offset, scale_bytes = self.reserve(rows * 4)
        if bias:
            bias_offset, bias_bytes = self.reserve(rows * 2)
        else:
            bias_offset, bias_bytes = 0xFFFFFFFF, 0
        return MatrixLayout(
            name=name,
            weight_offset=weight_offset,
            weight_bytes=weight_bytes,
            scale_offset=scale_offset,
            scale_bytes=scale_bytes,
            bias_offset=bias_offset,
            bias_bytes=bias_bytes,
            rows=rows,
            cols=cols,
        )


def build_layout(layers_count: int = LAYERS) -> dict:
    if layers_count < 1:
        raise ValueError("layers_count must be positive")
    allocator = Allocator(MODEL_BASE)
    embedding = allocator.matrix("embedding", VOCAB, HIDDEN)
    layers: list[LayerLayout] = []
    for layer in range(layers_count):
        attn_norm_offset, _ = allocator.reserve(HIDDEN * 2)
        qkv = allocator.matrix(f"layers.{layer}.qkv", QKV_ROWS, HIDDEN, bias=True)
        o = allocator.matrix(f"layers.{layer}.o", HIDDEN, HIDDEN)
        ffn_norm_offset, _ = allocator.reserve(HIDDEN * 2)
        gate_up = allocator.matrix(
            f"layers.{layer}.gate_up", GATE_UP_ROWS, HIDDEN
        )
        down = allocator.matrix(f"layers.{layer}.down", HIDDEN, INTERMEDIATE)
        layers.append(
            LayerLayout(
                layer=layer,
                attn_norm_offset=attn_norm_offset,
                qkv=qkv,
                o=o,
                ffn_norm_offset=ffn_norm_offset,
                gate_up=gate_up,
                down=down,
            )
        )
    final_norm_offset, _ = allocator.reserve(HIDDEN * 2)
    model_bytes = allocator.cursor - MODEL_BASE
    if allocator.cursor > MODEL_END:
        raise RuntimeError(
            f"model ends at 0x{allocator.cursor:08x}, beyond 0x{MODEL_END:08x}"
        )

    kv_tensor_bytes = (
        layers_count
        * KV_HEADS
        * CONTEXT
        * (HEAD_DIM // KV_LANES)
        * KV_WORD_BYTES
    )
    key_cache_offset = KV_BASE
    value_cache_offset = key_cache_offset + kv_tensor_bytes
    kv_used_end = value_cache_offset + kv_tensor_bytes
    if kv_used_end > ACTIVATION_BASE:
        raise RuntimeError("KV cache exceeds its DDR region")

    return {
        "format": "qwen2g_layout_v1",
        "constants": {
            "model_base": MODEL_BASE,
            "model_end": MODEL_END,
            "model_used_end": allocator.cursor,
            "model_bytes": model_bytes,
            "model_headroom_bytes": MODEL_END - allocator.cursor,
            "rope_offset": ROPE_BASE,
            "rope_bytes": ROPE_BYTES,
            "key_cache_offset": key_cache_offset,
            "value_cache_offset": value_cache_offset,
            "kv_tensor_bytes": kv_tensor_bytes,
            "kv_used_end": kv_used_end,
            "activation_base": ACTIVATION_BASE,
            "command_base": COMMAND_BASE,
            "hidden_size": HIDDEN,
            "intermediate_size": INTERMEDIATE,
            "num_layers": layers_count,
            "vocab_size": VOCAB,
            "qkv_rows": QKV_ROWS,
            "num_kv_heads": KV_HEADS,
            "head_dim": HEAD_DIM,
            "context": CONTEXT,
            "activation_bits": 24,
            "activation_fraction_bits": 10,
            "kv_word_bytes": KV_WORD_BYTES,
        },
        "embedding": asdict(embedding),
        "layers": [asdict(layer) for layer in layers],
        "final_norm_offset": final_norm_offset,
    }


def matrix_cpp(matrix: dict) -> str:
    return (
        "{"
        f"0x{matrix['weight_offset']:08x}U, "
        f"0x{matrix['scale_offset']:08x}U, "
        f"0x{matrix['bias_offset']:08x}U, "
        f"{matrix['rows']}U, {matrix['cols']}U"
        "}"
    )


def write_hls_header(layout: dict, output: Path = HLS_HEADER) -> None:
    c = layout["constants"]
    lines = [
        "#pragma once",
        "",
        "#include <ap_int.h>",
        "",
        "struct qwen2g_matrix_layout_t {",
        "    ap_uint<32> weight_offset;",
        "    ap_uint<32> scale_offset;",
        "    ap_uint<32> bias_offset;",
        "    ap_uint<32> rows;",
        "    ap_uint<32> cols;",
        "};",
        "",
        "struct qwen2g_layer_layout_t {",
        "    ap_uint<32> attn_norm_offset;",
        "    qwen2g_matrix_layout_t qkv;",
        "    qwen2g_matrix_layout_t o;",
        "    ap_uint<32> ffn_norm_offset;",
        "    qwen2g_matrix_layout_t gate_up;",
        "    qwen2g_matrix_layout_t down;",
        "};",
        "",
    ]
    for key, value in c.items():
        macro = "QWEN2G_" + key.upper()
        lines.append(f"static const ap_uint<32> {macro} = 0x{value:08x}U;")
    lines.extend(
        [
            "",
            f"static const unsigned QWEN2G_LAYER_COUNT = {c['num_layers']}U;",
            "",
            "static const qwen2g_matrix_layout_t QWEN2G_EMBEDDING =",
            f"    {matrix_cpp(layout['embedding'])};",
            "",
            "static const qwen2g_layer_layout_t "
            f"QWEN2G_LAYERS[{c['num_layers']}] = {{",
        ]
    )
    for layer in layout["layers"]:
        lines.append(
            "    {"
            f"0x{layer['attn_norm_offset']:08x}U, "
            f"{matrix_cpp(layer['qkv'])}, "
            f"{matrix_cpp(layer['o'])}, "
            f"0x{layer['ffn_norm_offset']:08x}U, "
            f"{matrix_cpp(layer['gate_up'])}, "
            f"{matrix_cpp(layer['down'])}"
            "},"
        )
    lines.extend(
        [
            "};",
            "",
            "static const ap_uint<32> QWEN2G_FINAL_NORM_OFFSET = "
            f"0x{layout['final_norm_offset']:08x}U;",
            "",
        ]
    )
    output.write_text("\n".join(lines), encoding="ascii")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--layers", type=int, default=LAYERS)
    parser.add_argument(
        "--layout-output", type=Path, default=ROOT / "model_layout.json"
    )
    parser.add_argument("--hls-header", type=Path, default=HLS_HEADER)
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    layout_output = args.layout_output.resolve()
    hls_header = args.hls_header.resolve()
    layout = build_layout(args.layers)
    layout_output.write_text(
        json.dumps(layout, indent=2), encoding="ascii"
    )
    write_hls_header(layout, hls_header)
    print(json.dumps(layout["constants"], indent=2))
    print(f"LAYOUT_JSON={layout_output}")
    print(f"HLS_HEADER={hls_header}")
    print("MODEL_LAYOUT_PASS")


if __name__ == "__main__":
    main()
