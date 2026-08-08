from __future__ import annotations

import argparse
import json
import math
import time
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np
import torch
from transformers import AutoTokenizer

import fixed_point_probe as fp


ROOT = Path(__file__).resolve().parent
DEFAULT_LAYOUT = ROOT / "model_layout.json"
DEFAULT_MODEL = Path(r"E:\accelerator\qwen2g\quantized\model.bin")
DEFAULT_METADATA = Path(r"E:\accelerator\qwen2g\quantized\metadata.bin")
DEFAULT_TOKENIZER = Path(r"E:\accelerator\qwen2g\model")
DEFAULT_REFERENCE = Path(r"E:\accelerator\qwen2g\lora\dialogue_test.json")
DEFAULT_PROMPT = "What is 2 plus 3? Answer in one short sentence."

LAYERS = 28
HIDDEN = 1536
INTERMEDIATE = 8960
Q_HEADS = 12
KV_HEADS = 2
HEAD_DIM = 128
CONTEXT = 4096
ROPE_OFFSET = 0x00010000
ATTN_SCALE_Q20 = 92682
STORED_BIAS_FRACTION_BITS = 10
LINEAR_GROUP_SIZE = 0
EXACT_RMSNORM = False
EXACT_ATTENTION = False
EXACT_SWIGLU = False
ATTENTION_SCORE_FRACTION_BITS = 8
ATTENTION_SCORE_RANGE_LOG2 = 7
COMPARE_ATTENTION = False

EXP_NEG = torch.from_numpy(fp.parse_lut("EXP_NEG_Q24"))
SIGMOID = torch.from_numpy(fp.parse_lut("SIGMOID_Q16"))


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=(
            "Run the complete FPGA integer inference path on the host, including "
            "RoPE, causal GQA, KV cache, and autoregressive generation"
        )
    )
    parser.add_argument("--layout", type=Path, default=DEFAULT_LAYOUT)
    parser.add_argument("--model", type=Path, default=DEFAULT_MODEL)
    parser.add_argument("--metadata", type=Path, default=DEFAULT_METADATA)
    parser.add_argument("--tokenizer", type=Path, default=DEFAULT_TOKENIZER)
    parser.add_argument("--reference", type=Path, default=DEFAULT_REFERENCE)
    parser.add_argument("--prompt", default=DEFAULT_PROMPT)
    parser.add_argument("--max-new-tokens", type=int, default=9)
    parser.add_argument("--threads", type=int, default=8)
    parser.add_argument("--activation-bits", type=int, default=24)
    parser.add_argument("--fraction-bits", type=int, default=10)
    parser.add_argument(
        "--linear-group-size",
        type=int,
        choices=(0, 16, 32, 64, 128, 256, 512),
        default=0,
        help=(
            "Activation quantization group size. Zero uses one scale for the "
            "whole vector, matching the current FPGA bitstream."
        ),
    )
    parser.add_argument(
        "--report-layers",
        action="store_true",
        help="Print the residual range after every transformer layer",
    )
    parser.add_argument(
        "--require-reference",
        action="store_true",
        help="Require the first generated token to match dialogue_test.json",
    )
    parser.add_argument("--exact-rmsnorm", action="store_true")
    parser.add_argument("--exact-attention", action="store_true")
    parser.add_argument("--exact-swiglu", action="store_true")
    parser.add_argument("--compare-attention", action="store_true")
    parser.add_argument(
        "--attention-score-fraction-bits",
        type=int,
        choices=(8, 10, 12, 14, 16),
        default=8,
        help="Fraction bits in the integer attention score before exp lookup",
    )
    parser.add_argument(
        "--attention-score-range-log2",
        type=int,
        choices=(7, 8, 9, 10, 11, 12, 13, 14),
        default=7,
        help="Signed attention score range is plus/minus 2**this value",
    )
    parser.add_argument(
        "--exact-nonlinear",
        action="store_true",
        help="Enable exact RMSNorm, attention softmax, and SiLU references",
    )
    return parser.parse_args()


@dataclass
class SaturationRecord:
    calls: int = 0
    values: int = 0
    clipped: int = 0
    largest_abs_input: int = 0


@dataclass
class SaturationTracker:
    bits: int
    records: dict[str, SaturationRecord] = field(default_factory=dict)

    @property
    def minimum(self) -> int:
        return -(1 << (self.bits - 1))

    @property
    def maximum(self) -> int:
        return (1 << (self.bits - 1)) - 1

    def clamp(self, label: str, values: torch.Tensor) -> torch.Tensor:
        record = self.records.setdefault(label, SaturationRecord())
        record.calls += 1
        record.values += values.numel()
        record.clipped += int(
            torch.count_nonzero((values < self.minimum) | (values > self.maximum))
        )
        if values.numel():
            largest = int(torch.max(torch.abs(values)))
            record.largest_abs_input = max(record.largest_abs_input, largest)
        return values.clamp(self.minimum, self.maximum).to(torch.int64)

    def total_clipped(self) -> int:
        return sum(record.clipped for record in self.records.values())

    def print_report(self) -> None:
        print("SATURATION_REPORT")
        for label, record in sorted(self.records.items()):
            print(
                f"  {label}: clipped={record.clipped}/{record.values} "
                f"calls={record.calls} largest_abs_input={record.largest_abs_input}"
            )
        print(f"SATURATION_TOTAL={self.total_clipped()}")


class RopeTable:
    def __init__(self, path: Path) -> None:
        expected_bytes = ROPE_OFFSET + CONTEXT * (HEAD_DIM // 2) * 2 * 2
        if path.stat().st_size < expected_bytes:
            raise RuntimeError(f"metadata is too small for the RoPE table: {path}")
        table = np.memmap(
            path,
            dtype="<i2",
            mode="r",
            offset=ROPE_OFFSET,
            shape=(CONTEXT, HEAD_DIM // 2, 2),
        )
        self.values = torch.from_numpy(
            np.array(table, dtype=np.int64, copy=True)
        )

    def get(self, positions: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
        selected = self.values[positions]
        return selected[:, :, 0], selected[:, :, 1]


def round_shift(values: torch.Tensor, shift: int) -> torch.Tensor:
    return fp.round_shift(values, shift)


def divide_round(
    numerator: torch.Tensor, denominator: torch.Tensor
) -> torch.Tensor:
    negative = numerator < 0
    magnitude = torch.where(negative, -numerator, numerator)
    quotient = (magnitude + denominator // 2) // denominator
    return torch.where(negative, -quotient, quotient)


def quantize_batch(values: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
    maximum = torch.amax(torch.abs(values), dim=1).clamp(min=1)
    reciprocal_q24 = ((127 << 24) + maximum // 2) // maximum
    quantized = round_shift(values * reciprocal_q24[:, None], 24)
    return quantized.clamp(-127, 127).to(torch.int8), maximum


def linear_batch(
    image: fp.ModelImage,
    values: torch.Tensor,
    matrix: dict,
    tracker: SaturationTracker,
) -> torch.Tensor:
    weights = image.matrix(matrix).contiguous()
    rows = int(matrix["rows"])
    cols = int(matrix["cols"])
    scales = image.scales(matrix) & ((1 << 19) - 1)
    group_size = LINEAR_GROUP_SIZE or cols
    output = torch.zeros((values.shape[0], rows), dtype=torch.int64)
    for group_begin in range(0, cols, group_size):
        group_end = min(group_begin + group_size, cols)
        input_q, input_max = quantize_batch(
            values[:, group_begin:group_end]
        )
        accumulator = torch._int_mm(
            weights[:, group_begin:group_end].contiguous(),
            input_q.transpose(0, 1).contiguous(),
        ).transpose(0, 1)
        requant_q24 = (input_max[:, None] * scales[None, :] + 63) // 127
        output += round_shift(
            accumulator.to(torch.int64) * requant_q24, 24
        )
    del weights
    bias = image.bias(matrix)
    if bias is not None:
        shift = STORED_BIAS_FRACTION_BITS - fp.ACT_FRACTION_BITS
        if shift > 0:
            bias = round_shift(bias, shift)
        elif shift < 0:
            bias = bias << -shift
        output += bias[None, :]
    return tracker.clamp(f"linear:{matrix['name']}", output)


def lm_head_argmax(
    image: fp.ModelImage, hidden: torch.Tensor
) -> tuple[int, list[tuple[int, int]]]:
    matrix = image.layout["embedding"]
    weights = image.matrix(matrix).contiguous()
    rows = int(matrix["rows"])
    cols = int(matrix["cols"])
    scales = image.scales(matrix) & ((1 << 19) - 1)
    group_size = LINEAR_GROUP_SIZE or cols
    scores = torch.zeros((hidden.shape[0], rows), dtype=torch.int64)
    for group_begin in range(0, cols, group_size):
        group_end = min(group_begin + group_size, cols)
        input_q, input_max = quantize_batch(
            hidden[:, group_begin:group_end]
        )
        accumulator = torch._int_mm(
            weights[:, group_begin:group_end].contiguous(),
            input_q.transpose(0, 1).contiguous(),
        ).transpose(0, 1)
        requant_q24 = (input_max[:, None] * scales[None, :] + 63) // 127
        scores += round_shift(
            accumulator.to(torch.int64) * requant_q24, 24
        )
    del weights
    scores = scores[0]
    top_values, top_indices = torch.topk(scores, 8)
    top = [
        (int(index), int(value))
        for value, index in zip(top_values, top_indices)
    ]
    return int(top_indices[0]), top


def embeddings(
    image: fp.ModelImage,
    token_ids: list[int],
    tracker: SaturationTracker,
) -> torch.Tensor:
    rows = [image.embedding(token_id) for token_id in token_ids]
    values = torch.stack(rows)
    return tracker.clamp("embedding", values)


def rmsnorm_batch(
    image: fp.ModelImage,
    values: torch.Tensor,
    offset: int,
    tracker: SaturationTracker,
) -> torch.Tensor:
    gamma = image.vector_i16(offset, HIDDEN)
    if EXACT_RMSNORM:
        real_values = values.to(torch.float64) / (
            1 << fp.ACT_FRACTION_BITS
        )
        real_gamma = gamma.to(torch.float64) / (1 << 14)
        variance = torch.mean(real_values * real_values, dim=1, keepdim=True)
        output = torch.round(
            real_values
            * torch.rsqrt(variance + 1e-6)
            * real_gamma[None, :]
            * (1 << fp.ACT_FRACTION_BITS)
        ).to(torch.int64)
        return tracker.clamp("rmsnorm_exact", output)
    sum_sq_q20 = torch.sum(values * values, dim=1, dtype=torch.int64)
    mean_q20 = (sum_sq_q20 + HIDDEN // 2) // HIDDEN
    epsilon_raw = max(
        1, round(1e-6 * (1 << (2 * fp.ACT_FRACTION_BITS)))
    )
    mean_q20 += epsilon_raw
    inv_rms_q20 = torch.tensor(
        [
            fp.reciprocal_sqrt_q20(
                int(value), 2 * fp.ACT_FRACTION_BITS
            )
            for value in mean_q20
        ],
        dtype=torch.int64,
    )
    output = round_shift(
        values * gamma[None, :] * inv_rms_q20[:, None], 34
    )
    return tracker.clamp("rmsnorm", output)


def apply_rope_batch(
    qkv: torch.Tensor,
    positions: torch.Tensor,
    rope: RopeTable,
    tracker: SaturationTracker,
) -> torch.Tensor:
    cosine, sine = rope.get(positions)
    output = qkv.clone()

    q = output[:, :HIDDEN].reshape(-1, Q_HEADS, HEAD_DIM)
    q0 = q[:, :, : HEAD_DIM // 2].clone()
    q1 = q[:, :, HEAD_DIM // 2 :].clone()
    q[:, :, : HEAD_DIM // 2] = tracker.clamp(
        "rope_q",
        round_shift(
            q0 * cosine[:, None, :] - q1 * sine[:, None, :], 15
        ),
    )
    q[:, :, HEAD_DIM // 2 :] = tracker.clamp(
        "rope_q",
        round_shift(
            q1 * cosine[:, None, :] + q0 * sine[:, None, :], 15
        ),
    )

    key_start = HIDDEN
    key_end = key_start + KV_HEADS * HEAD_DIM
    k = output[:, key_start:key_end].reshape(-1, KV_HEADS, HEAD_DIM)
    k0 = k[:, :, : HEAD_DIM // 2].clone()
    k1 = k[:, :, HEAD_DIM // 2 :].clone()
    k[:, :, : HEAD_DIM // 2] = tracker.clamp(
        "rope_k",
        round_shift(
            k0 * cosine[:, None, :] - k1 * sine[:, None, :], 15
        ),
    )
    k[:, :, HEAD_DIM // 2 :] = tracker.clamp(
        "rope_k",
        round_shift(
            k1 * cosine[:, None, :] + k0 * sine[:, None, :], 15
        ),
    )
    return output


def exp_neg_q24(
    distance_raw: torch.Tensor, score_fraction_bits: int
) -> torch.Tensor:
    interpolation_bits = score_fraction_bits - 4
    interpolation_scale = 1 << interpolation_bits
    distance = distance_raw.clamp(0, 16 << score_fraction_bits)
    index = (distance >> interpolation_bits).clamp(max=256)
    fraction = distance & (interpolation_scale - 1)
    y0 = EXP_NEG[index]
    y1 = EXP_NEG[(index + 1).clamp(max=256)]
    interpolated = y0 - (
        (
            (y0 - y1) * fraction
            + (interpolation_scale // 2)
        )
        >> interpolation_bits
    )
    return torch.where(
        distance >= (16 << score_fraction_bits),
        EXP_NEG[256],
        interpolated,
    )


def attention_batch(
    qkv: torch.Tensor,
    positions: torch.Tensor,
    key_cache: torch.Tensor,
    value_cache: torch.Tensor,
    tracker: SaturationTracker,
    layer_index: int,
) -> torch.Tensor:
    token_count = qkv.shape[0]
    q = qkv[:, :HIDDEN].reshape(token_count, Q_HEADS, HEAD_DIM)
    output = torch.empty((token_count, Q_HEADS, HEAD_DIM), dtype=torch.int64)
    exact_output = (
        torch.empty_like(output) if COMPARE_ATTENTION else None
    )
    exact_score_abs_max = 0.0
    heads_per_kv = Q_HEADS // KV_HEADS

    for query_index, position_tensor in enumerate(positions):
        position = int(position_tensor)
        for q_head in range(Q_HEADS):
            kv_head = q_head // heads_per_kv
            keys = key_cache[: position + 1, kv_head, :]
            if EXACT_ATTENTION or COMPARE_ATTENTION:
                score = torch.sum(
                    keys.to(torch.float64)
                    * q[query_index, q_head, :].to(torch.float64)[None, :],
                    dim=1,
                )
                score /= (
                    (1 << (2 * fp.ACT_FRACTION_BITS))
                    * math.sqrt(HEAD_DIM)
                )
                exact_score_abs_max = max(
                    exact_score_abs_max,
                    float(torch.max(torch.abs(score))),
                )
                probability_float = torch.softmax(score, dim=0)
                context = torch.round(
                    torch.sum(
                        value_cache[: position + 1, kv_head, :].to(
                            torch.float64
                        )
                        * probability_float[:, None],
                        dim=0,
                    )
                ).to(torch.int64)
                if EXACT_ATTENTION:
                    output[query_index, q_head, :] = tracker.clamp(
                        "attention_exact", context
                    )
                    continue
                exact_output[query_index, q_head, :] = context
            dot = torch.sum(
                keys * q[query_index, q_head, :][None, :],
                dim=1,
                dtype=torch.int64,
            )
            score_shift = (
                2 * fp.ACT_FRACTION_BITS
                + 20
                - ATTENTION_SCORE_FRACTION_BITS
            )
            score = round_shift(dot * ATTN_SCALE_Q20, score_shift)
            score_minimum = -(
                (1 << ATTENTION_SCORE_RANGE_LOG2)
                << ATTENTION_SCORE_FRACTION_BITS
            )
            score_maximum = (
                (1 << ATTENTION_SCORE_RANGE_LOG2)
                << ATTENTION_SCORE_FRACTION_BITS
            ) - 1
            score = score.clamp(score_minimum, score_maximum)
            maximum = torch.max(score)
            probability = exp_neg_q24(
                maximum - score, ATTENTION_SCORE_FRACTION_BITS
            )
            denominator = torch.sum(probability, dtype=torch.int64)
            context_acc = torch.sum(
                value_cache[: position + 1, kv_head, :]
                * probability[:, None],
                dim=0,
                dtype=torch.int64,
            )
            output[query_index, q_head, :] = tracker.clamp(
                "attention",
                divide_round(context_acc, denominator),
            )
    if exact_output is not None:
        difference = output - exact_output
        print(
            f"ATTENTION_ERROR layer={layer_index:02d} "
            f"tokens={token_count} "
            f"mae_raw={float(difference.abs().double().mean()):.6f} "
            f"max_raw={int(difference.abs().max())} "
            f"exact_mean_abs_raw="
            f"{float(exact_output.abs().double().mean()):.6f} "
            f"exact_score_abs_max={exact_score_abs_max:.6f}",
            flush=True,
        )
    return output.reshape(token_count, HIDDEN)


def swiglu_batch(
    values: torch.Tensor, tracker: SaturationTracker
) -> torch.Tensor:
    gate = values[:, :INTERMEDIATE]
    up = values[:, INTERMEDIATE:]
    if EXACT_SWIGLU:
        gate_real = gate.to(torch.float64) / (
            1 << fp.ACT_FRACTION_BITS
        )
        up_real = up.to(torch.float64) / (1 << fp.ACT_FRACTION_BITS)
        output = torch.round(
            torch.nn.functional.silu(gate_real)
            * up_real
            * (1 << fp.ACT_FRACTION_BITS)
        ).to(torch.int64)
        return tracker.clamp("swiglu_exact", output)
    raw = gate.clamp(-8192, 8192)
    offset = raw + 8192
    index = (offset >> 6).clamp(0, 256)
    fraction = offset & 0x3F
    next_index = (index + 1).clamp(max=256)
    sigmoid = SIGMOID[index] + (
        (SIGMOID[next_index] - SIGMOID[index]) * fraction + 32
    ) // 64
    sigmoid = torch.where(gate <= -8192, SIGMOID[0], sigmoid)
    sigmoid = torch.where(gate >= 8192, SIGMOID[256], sigmoid)
    silu_q10 = round_shift(gate * sigmoid, 16)
    output = round_shift(silu_q10 * up, fp.ACT_FRACTION_BITS)
    return tracker.clamp("swiglu", output)


class FixedPointGenerator:
    def __init__(
        self,
        image: fp.ModelImage,
        rope: RopeTable,
        tokenizer: AutoTokenizer,
        tracker: SaturationTracker,
        max_tokens: int,
        report_layers: bool,
    ) -> None:
        self.image = image
        self.rope = rope
        self.tokenizer = tokenizer
        self.tracker = tracker
        self.report_layers = report_layers
        self.key_cache = torch.zeros(
            (LAYERS, max_tokens, KV_HEADS, HEAD_DIM), dtype=torch.int64
        )
        self.value_cache = torch.zeros_like(self.key_cache)

    def forward_tokens(
        self, token_ids: list[int], base_position: int
    ) -> torch.Tensor:
        positions = torch.arange(
            base_position, base_position + len(token_ids), dtype=torch.int64
        )
        hidden = embeddings(self.image, token_ids, self.tracker)

        for layer_index, layer in enumerate(self.image.layout["layers"]):
            normalized = rmsnorm_batch(
                self.image,
                hidden,
                int(layer["attn_norm_offset"]),
                self.tracker,
            )
            qkv = linear_batch(
                self.image, normalized, layer["qkv"], self.tracker
            )
            qkv = apply_rope_batch(qkv, positions, self.rope, self.tracker)

            key_start = HIDDEN
            key_end = key_start + KV_HEADS * HEAD_DIM
            value_end = key_end + KV_HEADS * HEAD_DIM
            self.key_cache[
                layer_index,
                base_position : base_position + len(token_ids),
            ] = qkv[:, key_start:key_end].reshape(
                -1, KV_HEADS, HEAD_DIM
            )
            self.value_cache[
                layer_index,
                base_position : base_position + len(token_ids),
            ] = qkv[:, key_end:value_end].reshape(
                -1, KV_HEADS, HEAD_DIM
            )

            attention = attention_batch(
                qkv,
                positions,
                self.key_cache[layer_index],
                self.value_cache[layer_index],
                self.tracker,
                layer_index,
            )
            projected = linear_batch(
                self.image, attention, layer["o"], self.tracker
            )
            hidden = self.tracker.clamp(
                "residual_attention", hidden + projected
            )

            normalized = rmsnorm_batch(
                self.image,
                hidden,
                int(layer["ffn_norm_offset"]),
                self.tracker,
            )
            gate_up = linear_batch(
                self.image, normalized, layer["gate_up"], self.tracker
            )
            ffn = swiglu_batch(gate_up, self.tracker)
            down = linear_batch(
                self.image, ffn, layer["down"], self.tracker
            )
            hidden = self.tracker.clamp("residual_ffn", hidden + down)

            if self.report_layers:
                print(
                    f"LAYER={layer_index:02d} tokens={len(token_ids)} "
                    f"min={int(hidden.min())} max={int(hidden.max())} "
                    f"mean_abs={float(hidden.abs().double().mean()):.2f} "
                    f"clipped_total={self.tracker.total_clipped()}",
                    flush=True,
                )

        return rmsnorm_batch(
            self.image,
            hidden,
            int(self.image.layout["final_norm_offset"]),
            self.tracker,
        )

    def generate(
        self, prompt_ids: list[int], max_new_tokens: int
    ) -> tuple[list[int], list[list[tuple[int, int]]]]:
        print(f"PREFILL_START tokens={len(prompt_ids)}", flush=True)
        final_hidden = self.forward_tokens(prompt_ids, 0)[-1:]
        generated: list[int] = []
        top_history: list[list[tuple[int, int]]] = []

        for generated_index in range(max_new_tokens):
            next_token, top = lm_head_argmax(self.image, final_hidden)
            generated.append(next_token)
            top_history.append(top)
            decoded = self.tokenizer.decode(
                generated, skip_special_tokens=False
            )
            print(
                f"GENERATED index={generated_index} token={next_token} "
                f"piece={self.tokenizer.decode([next_token])!r} "
                f"text={decoded!r}",
                flush=True,
            )
            if (
                next_token == int(self.tokenizer.eos_token_id)
                or generated_index + 1 == max_new_tokens
            ):
                break
            position = len(prompt_ids) + generated_index
            final_hidden = self.forward_tokens([next_token], position)
        return generated, top_history


def expected_tokens(reference_path: Path, prompt: str) -> list[int] | None:
    if not reference_path.is_file():
        return None
    report = json.loads(reference_path.read_text(encoding="utf-8"))
    for result in report.get("results", []):
        if result.get("prompt") == prompt:
            return [int(token) for token in result["generated_token_ids"]]
    return None


def main() -> None:
    global EXP_NEG, SIGMOID, LINEAR_GROUP_SIZE
    global EXACT_RMSNORM, EXACT_ATTENTION, EXACT_SWIGLU
    global ATTENTION_SCORE_FRACTION_BITS, ATTENTION_SCORE_RANGE_LOG2
    global COMPARE_ATTENTION
    args = parse_args()
    if args.threads <= 0:
        raise ValueError("--threads must be positive")
    if args.max_new_tokens <= 0:
        raise ValueError("--max-new-tokens must be positive")
    if not 4 <= args.fraction_bits <= 12:
        raise ValueError("--fraction-bits must be between 4 and 12")
    if not 16 <= args.activation_bits <= 24:
        raise ValueError("--activation-bits must be between 16 and 24")

    fp.ACT_FRACTION_BITS = args.fraction_bits
    fp.ACTIVATION_BITS = args.activation_bits
    LINEAR_GROUP_SIZE = args.linear_group_size
    EXACT_RMSNORM = args.exact_nonlinear or args.exact_rmsnorm
    EXACT_ATTENTION = args.exact_nonlinear or args.exact_attention
    EXACT_SWIGLU = args.exact_nonlinear or args.exact_swiglu
    ATTENTION_SCORE_FRACTION_BITS = args.attention_score_fraction_bits
    ATTENTION_SCORE_RANGE_LOG2 = args.attention_score_range_log2
    COMPARE_ATTENTION = args.compare_attention
    torch.set_num_threads(args.threads)
    EXP_NEG = EXP_NEG.to(torch.int64)
    SIGMOID = SIGMOID.to(torch.int64)

    tokenizer = AutoTokenizer.from_pretrained(
        args.tokenizer, local_files_only=True, trust_remote_code=False
    )
    prompt_ids = tokenizer.apply_chat_template(
        [{"role": "user", "content": args.prompt}],
        tokenize=True,
        add_generation_prompt=True,
    )
    if len(prompt_ids) + args.max_new_tokens > CONTEXT:
        raise ValueError("prompt and output exceed the FPGA context")

    image = fp.ModelImage(args.model, args.layout)
    rope = RopeTable(args.metadata)
    tracker = SaturationTracker(args.activation_bits)
    generator = FixedPointGenerator(
        image,
        rope,
        tokenizer,
        tracker,
        len(prompt_ids) + args.max_new_tokens,
        args.report_layers,
    )

    print(
        f"FIXED_POINT_CONFIG=Q{args.activation_bits - args.fraction_bits}."
        f"{args.fraction_bits} threads={args.threads} "
        f"linear_group_size={args.linear_group_size or 'full'} "
        f"exact_rmsnorm={EXACT_RMSNORM} "
        f"exact_attention={EXACT_ATTENTION} "
        f"exact_swiglu={EXACT_SWIGLU} "
        f"attention_score_q={ATTENTION_SCORE_FRACTION_BITS} "
        f"attention_score_range=+/-{1 << ATTENTION_SCORE_RANGE_LOG2}"
    )
    print(f"PROMPT={args.prompt!r}")
    print(f"PROMPT_TOKENS={prompt_ids}")
    started = time.perf_counter()
    generated, top_history = generator.generate(
        prompt_ids, args.max_new_tokens
    )
    elapsed = time.perf_counter() - started

    text = tokenizer.decode(generated, skip_special_tokens=True).strip()
    expected = expected_tokens(args.reference, args.prompt)
    matching_prefix = 0
    if expected is not None:
        for actual, reference in zip(generated, expected):
            if actual != reference:
                break
            matching_prefix += 1

    print(f"RESULT_TOKEN_IDS={generated}")
    print(f"RESULT_TEXT={text!r}")
    print(f"REFERENCE_TOKEN_IDS={expected}")
    print(f"REFERENCE_PREFIX_MATCH={matching_prefix}")
    print(f"TOP8_HISTORY={top_history}")
    print(f"ELAPSED_SECONDS={elapsed:.3f}")
    tracker.print_report()
    if not text or not any(character.isalnum() for character in text):
        raise RuntimeError(
            "fixed-point generation produced no alphanumeric response"
        )
    if (
        args.require_reference
        and expected is not None
        and generated[0] != expected[0]
    ):
        raise RuntimeError(
            f"first generated token {generated[0]} does not match "
            f"reference token {expected[0]}"
        )
    if tracker.total_clipped() != 0:
        raise RuntimeError(
            f"fixed-point generation clipped {tracker.total_clipped()} values"
        )
    print("FIXED_POINT_GENERATION_PASS")


if __name__ == "__main__":
    main()
