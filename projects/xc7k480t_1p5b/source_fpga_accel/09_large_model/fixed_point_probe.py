from __future__ import annotations

import argparse
import json
import math
import re
from pathlib import Path

import numpy as np
import torch
from transformers import AutoTokenizer


ROOT = Path(__file__).resolve().parent
DEFAULT_LAYOUT = ROOT / "model_layout.json"
DEFAULT_MODEL = Path(r"E:\accelerator\qwen2g\quantized\model.bin")
DEFAULT_TOKENIZER = Path(r"E:\accelerator\qwen2g\model")
LUT_HEADER = ROOT.parent / "06_hls_ops" / "src" / "approx_luts.h"
Q24 = 1 << 24
STORED_BIAS_FRACTION_BITS = 10
ACT_FRACTION_BITS = 10
ACTIVATION_BITS = 16
HIDDEN = 1536
INTERMEDIATE = 8960
Q_HEADS = 12
KV_HEADS = 2
HEAD_DIM = 128


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Run a single-token software probe of the FPGA fixed-point model"
    )
    parser.add_argument("--layout", type=Path, default=DEFAULT_LAYOUT)
    parser.add_argument("--model", type=Path, default=DEFAULT_MODEL)
    parser.add_argument("--tokenizer", type=Path, default=DEFAULT_TOKENIZER)
    parser.add_argument("--text", default="Hello")
    parser.add_argument("--threads", type=int, default=8)
    parser.add_argument("--fraction-bits", type=int, default=10)
    parser.add_argument("--activation-bits", type=int, choices=(16, 20, 24), default=16)
    parser.add_argument("--verbose-layers", type=int, default=0)
    return parser.parse_args()


def parse_lut(name: str) -> np.ndarray:
    source = LUT_HEADER.read_text(encoding="ascii")
    match = re.search(rf"{name}\[[0-9]+\]\s*=\s*\{{(.*?)\}};", source, re.S)
    if not match:
        raise RuntimeError(f"LUT not found: {name}")
    values = [int(value) for value in re.findall(r"\d+", match.group(1))]
    return np.asarray(values, dtype=np.int64)


INV_SQRT = parse_lut("INV_SQRT_MANTISSA_Q22")
SIGMOID = parse_lut("SIGMOID_Q16")


def round_shift(values: torch.Tensor, shift: int) -> torch.Tensor:
    if shift == 0:
        return values
    negative = values < 0
    magnitude = torch.where(negative, -values, values)
    rounded = (magnitude + (1 << (shift - 1))) >> shift
    return torch.where(negative, -rounded, rounded)


def saturate_q10(values: torch.Tensor) -> torch.Tensor:
    minimum = -(1 << (ACTIVATION_BITS - 1))
    maximum = (1 << (ACTIVATION_BITS - 1)) - 1
    return values.clamp(minimum, maximum).to(torch.int64)


def reciprocal_sqrt_q20(value: int, value_fraction_bits: int) -> int:
    if value == 0:
        return 0xFFFFFFFF
    msb = value.bit_length() - 1
    index = (
        value >> (msb - 8)
        if msb >= 8
        else value << (8 - msb)
    ) & 0xFF
    base_q22 = int(INV_SQRT[index])
    exponent = msb - value_fraction_bits
    if exponent >= 0:
        half_exponent = exponent // 2
        odd_exponent = bool(exponent & 1)
    else:
        magnitude = -exponent
        half_exponent = -(magnitude // 2)
        odd_exponent = bool(magnitude & 1)
        if odd_exponent:
            half_exponent -= 1
    if odd_exponent:
        base_q22 = (base_q22 * 46341 + 32768) >> 16
    result_q20 = (base_q22 + 2) >> 2
    if half_exponent > 0:
        result_q20 >>= half_exponent
    elif half_exponent < 0:
        result_q20 <<= -half_exponent
    return min(result_q20, 0xFFFFFFFF)


class ModelImage:
    def __init__(self, model_path: Path, layout_path: Path) -> None:
        self.path = model_path
        self.layout = json.loads(layout_path.read_text(encoding="utf-8"))
        self.base = int(self.layout["constants"]["model_base"])
        expected = int(self.layout["constants"]["model_bytes"])
        if model_path.stat().st_size != expected:
            raise RuntimeError(
                f"model size mismatch: {model_path.stat().st_size} != {expected}"
            )

    def _offset(self, absolute_address: int) -> int:
        offset = absolute_address - self.base
        if offset < 0:
            raise ValueError(f"address is outside model.bin: 0x{absolute_address:x}")
        return offset

    def vector_i16(self, absolute_address: int, count: int) -> torch.Tensor:
        values = np.memmap(
            self.path,
            dtype="<i2",
            mode="r",
            offset=self._offset(absolute_address),
            shape=(count,),
        )
        return torch.from_numpy(np.array(values, dtype=np.int64, copy=True))

    def scales(self, matrix: dict) -> torch.Tensor:
        values = np.memmap(
            self.path,
            dtype="<u4",
            mode="r",
            offset=self._offset(int(matrix["scale_offset"])),
            shape=(int(matrix["rows"]),),
        )
        return torch.from_numpy(np.array(values, dtype=np.int64, copy=True))

    def matrix(self, matrix: dict) -> torch.Tensor:
        rows = int(matrix["rows"])
        cols = int(matrix["cols"])
        padded_rows = math.ceil(rows / 4) * 4
        padded_cols = math.ceil(cols / 16) * 16
        tiled = np.memmap(
            self.path,
            dtype=np.int8,
            mode="r",
            offset=self._offset(int(matrix["weight_offset"])),
            shape=(padded_rows // 4, padded_cols // 16, 4, 16),
        )
        unpacked = tiled.transpose(0, 2, 1, 3).reshape(padded_rows, padded_cols)
        return torch.from_numpy(np.array(unpacked[:rows, :cols], copy=True))

    def embedding(self, token_id: int) -> torch.Tensor:
        matrix = self.layout["embedding"]
        rows = int(matrix["rows"])
        cols = int(matrix["cols"])
        if not 0 <= token_id < rows:
            raise ValueError(f"token ID outside vocabulary: {token_id}")
        k_tiles = math.ceil(cols / 16)
        tiled = np.memmap(
            self.path,
            dtype=np.int8,
            mode="r",
            offset=self._offset(int(matrix["weight_offset"])),
            shape=(math.ceil(rows / 4), k_tiles, 4, 16),
        )
        row = np.array(
            tiled[token_id // 4, :, token_id % 4, :].reshape(-1)[:cols],
            dtype=np.int64,
            copy=True,
        )
        scale = int(self.scales(matrix)[token_id]) & ((1 << 19) - 1)
        product = torch.from_numpy(row) * scale
        return saturate_q10(round_shift(product, 24 - ACT_FRACTION_BITS))

    def bias(self, matrix: dict) -> torch.Tensor | None:
        offset = int(matrix["bias_offset"])
        if offset == 0xFFFFFFFF:
            return None
        return self.vector_i16(offset, int(matrix["rows"]))


def rmsnorm(image: ModelImage, values: torch.Tensor, offset: int) -> torch.Tensor:
    gamma = image.vector_i16(offset, HIDDEN)
    sum_sq_q20 = int(torch.sum(values * values, dtype=torch.int64))
    mean_q20 = (sum_sq_q20 + HIDDEN // 2) // HIDDEN
    epsilon_raw = max(1, round(1e-6 * (1 << (2 * ACT_FRACTION_BITS))))
    mean_q20 += epsilon_raw
    inv_rms_q20 = reciprocal_sqrt_q20(mean_q20, 2 * ACT_FRACTION_BITS)
    return saturate_q10(round_shift(values * gamma * inv_rms_q20, 34))


def quantize_input(values: torch.Tensor) -> tuple[torch.Tensor, int]:
    maximum = int(torch.max(torch.abs(values)))
    if maximum == 0:
        maximum = 1
    reciprocal_q24 = ((127 << 24) + maximum // 2) // maximum
    quantized = round_shift(values * reciprocal_q24, 24).clamp(-127, 127)
    return quantized.to(torch.int8), maximum


def linear(image: ModelImage, values: torch.Tensor, matrix: dict) -> torch.Tensor:
    input_q, input_max = quantize_input(values)
    weights = image.matrix(matrix)
    accumulator = torch._int_mm(weights, input_q.reshape(-1, 1)).reshape(-1)
    del weights
    scales = image.scales(matrix) & ((1 << 19) - 1)
    requant_q24 = (input_max * scales + 63) // 127
    output = round_shift(accumulator.to(torch.int64) * requant_q24, 24)
    bias = image.bias(matrix)
    if bias is not None:
        shift = STORED_BIAS_FRACTION_BITS - ACT_FRACTION_BITS
        if shift > 0:
            bias = round_shift(bias, shift)
        elif shift < 0:
            bias = bias << -shift
        output += bias
    return saturate_q10(output)


def swiglu(values: torch.Tensor) -> torch.Tensor:
    gate = values[:INTERMEDIATE]
    up = values[INTERMEDIATE:]
    raw = gate.clamp(-8192, 8192)
    offset = raw + 8192
    index = (offset >> 6).clamp(0, 256)
    fraction = offset & 0x3F
    table = torch.from_numpy(SIGMOID)
    next_index = (index + 1).clamp(max=256)
    sigmoid = table[index] + ((table[next_index] - table[index]) * fraction + 32) // 64
    sigmoid = torch.where(gate <= -8192, table[0], sigmoid)
    sigmoid = torch.where(gate >= 8192, table[256], sigmoid)
    silu_q10 = round_shift(gate * sigmoid, 16)
    return saturate_q10(round_shift(silu_q10 * up, ACT_FRACTION_BITS))


def attention_position_zero(qkv: torch.Tensor) -> torch.Tensor:
    value_base = HIDDEN + KV_HEADS * HEAD_DIM
    values = qkv[value_base : value_base + KV_HEADS * HEAD_DIM]
    output = torch.empty(HIDDEN, dtype=torch.int64)
    heads_per_kv = Q_HEADS // KV_HEADS
    for q_head in range(Q_HEADS):
        kv_head = q_head // heads_per_kv
        output[q_head * HEAD_DIM : (q_head + 1) * HEAD_DIM] = values[
            kv_head * HEAD_DIM : (kv_head + 1) * HEAD_DIM
        ]
    return output


def report(label: str, values: torch.Tensor) -> None:
    minimum = -(1 << (ACTIVATION_BITS - 1))
    maximum = (1 << (ACTIVATION_BITS - 1)) - 1
    saturated = int(torch.count_nonzero((values == minimum) | (values == maximum)))
    print(
        f"{label} min={int(values.min())} max={int(values.max())} "
        f"mean_abs_raw={float(values.abs().double().mean()):.2f} "
        f"mean_abs_real={float(values.abs().double().mean()) / (1 << ACT_FRACTION_BITS):.4f} "
        f"saturated={saturated}/{values.numel()}"
    )


def main() -> None:
    global ACT_FRACTION_BITS, ACTIVATION_BITS
    args = parse_args()
    if args.threads <= 0:
        raise ValueError("--threads must be positive")
    if not 4 <= args.fraction_bits <= 12:
        raise ValueError("--fraction-bits must be between 4 and 12")
    ACT_FRACTION_BITS = args.fraction_bits
    ACTIVATION_BITS = args.activation_bits
    torch.set_num_threads(args.threads)
    image = ModelImage(args.model, args.layout)
    tokenizer = AutoTokenizer.from_pretrained(
        args.tokenizer, local_files_only=True, trust_remote_code=False
    )
    token_ids = tokenizer.encode(args.text, add_special_tokens=False)
    if len(token_ids) != 1:
        raise ValueError(f"probe text must encode to one token, got {token_ids}")

    hidden = image.embedding(token_ids[0])
    print(
        f"INPUT_TOKEN={token_ids[0]} text={args.text!r} "
        f"ACTIVATION_Q={ACTIVATION_BITS - ACT_FRACTION_BITS}.{ACT_FRACTION_BITS}"
    )
    report("embedding", hidden)
    for layer_index, layer in enumerate(image.layout["layers"]):
        normalized = rmsnorm(image, hidden, int(layer["attn_norm_offset"]))
        qkv = linear(image, normalized, layer["qkv"])
        attention = attention_position_zero(qkv)
        projected = linear(image, attention, layer["o"])
        hidden = saturate_q10(hidden + projected)
        if layer_index < args.verbose_layers:
            report(f"layer_{layer_index:02d}_attn_norm", normalized)
            report(f"layer_{layer_index:02d}_qkv", qkv)
            report(f"layer_{layer_index:02d}_attention", attention)
            report(f"layer_{layer_index:02d}_o", projected)
            report(f"layer_{layer_index:02d}_after_attn", hidden)
        normalized = rmsnorm(image, hidden, int(layer["ffn_norm_offset"]))
        gate_up = linear(image, normalized, layer["gate_up"])
        ffn = swiglu(gate_up)
        down = linear(image, ffn, layer["down"])
        if layer_index < args.verbose_layers:
            report(f"layer_{layer_index:02d}_ffn_norm", normalized)
            report(f"layer_{layer_index:02d}_gate_up", gate_up)
            report(f"layer_{layer_index:02d}_swiglu", ffn)
            report(f"layer_{layer_index:02d}_down", down)
        hidden = saturate_q10(hidden + down)
        report(f"layer_{layer_index:02d}", hidden)

    hidden = rmsnorm(image, hidden, int(image.layout["final_norm_offset"]))
    report("final_norm", hidden)
    logits = linear(image, hidden, image.layout["embedding"])
    next_token = int(torch.argmax(logits))
    top_values, top_indices = torch.topk(logits, 8)
    print(f"NEXT_TOKEN={next_token} text={tokenizer.decode([next_token])!r}")
    print(
        "TOP8="
        + repr(
            [
                (int(index), int(value), tokenizer.decode([int(index)]))
                for value, index in zip(top_values, top_indices)
            ]
        )
    )


if __name__ == "__main__":
    main()
