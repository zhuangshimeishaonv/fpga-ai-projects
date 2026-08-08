from __future__ import annotations

import argparse
import json
import math
import time
from pathlib import Path

import torch
import torch.nn.functional as F
from transformers import AutoTokenizer

import fixed_point_generate as fixed
import fixed_point_probe as fp


DEFAULT_PROMPT = "What is 2 plus 3? Answer in one short sentence."
Q24 = float(1 << 24)
Q14 = float(1 << 14)
Q10 = float(1 << 10)
ACTIVATION_GROUP_SIZE = 0


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=(
            "Run floating-point inference directly from the FPGA INT8 weight "
            "image to separate export errors from fixed-point operator errors"
        )
    )
    parser.add_argument("--layout", type=Path, default=fixed.DEFAULT_LAYOUT)
    parser.add_argument("--model", type=Path, default=fixed.DEFAULT_MODEL)
    parser.add_argument("--metadata", type=Path, default=fixed.DEFAULT_METADATA)
    parser.add_argument("--tokenizer", type=Path, default=fixed.DEFAULT_TOKENIZER)
    parser.add_argument("--reference", type=Path, default=fixed.DEFAULT_REFERENCE)
    parser.add_argument("--prompt", default=DEFAULT_PROMPT)
    parser.add_argument("--max-new-tokens", type=int, default=9)
    parser.add_argument("--threads", type=int, default=8)
    parser.add_argument("--report-layers", action="store_true")
    parser.add_argument("--require-reference", action="store_true")
    parser.add_argument(
        "--activation-group-size",
        type=int,
        choices=(-1, 0, 16, 32, 64, 128, 256, 512),
        default=0,
        help=(
            "Fake-quantize linear inputs to INT8. Zero disables activation "
            "quantization; -1 uses one scale for the full vector."
        ),
    )
    return parser.parse_args()


def embedding(image: fp.ModelImage, token_ids: list[int]) -> torch.Tensor:
    matrix = image.layout["embedding"]
    indices = torch.tensor(token_ids, dtype=torch.int64)
    all_weights = image.matrix(matrix)
    selected = all_weights[indices].to(torch.float32)
    del all_weights
    scales = image.scales(matrix)[indices].to(torch.float32) / Q24
    return selected * scales[:, None]


def linear(
    image: fp.ModelImage, values: torch.Tensor, matrix: dict
) -> torch.Tensor:
    if ACTIVATION_GROUP_SIZE:
        group_size = (
            values.shape[1]
            if ACTIVATION_GROUP_SIZE < 0
            else ACTIVATION_GROUP_SIZE
        )
        quantized_values = torch.empty_like(values)
        for group_begin in range(0, values.shape[1], group_size):
            group_end = min(group_begin + group_size, values.shape[1])
            group = values[:, group_begin:group_end]
            maximum = torch.amax(torch.abs(group), dim=1, keepdim=True)
            scale = torch.clamp(maximum / 127.0, min=1.0 / Q24)
            quantized_values[:, group_begin:group_end] = (
                torch.round(group / scale).clamp(-127, 127) * scale
            )
        values = quantized_values
    weights = image.matrix(matrix).to(torch.float32)
    output = torch.matmul(values, weights.transpose(0, 1))
    del weights
    scales = image.scales(matrix).to(torch.float32) / Q24
    output *= scales[None, :]
    bias = image.bias(matrix)
    if bias is not None:
        output += bias.to(torch.float32)[None, :] / Q10
    return output


def rmsnorm(
    image: fp.ModelImage, values: torch.Tensor, offset: int
) -> torch.Tensor:
    gamma = image.vector_i16(offset, fixed.HIDDEN).to(torch.float32) / Q14
    variance = torch.mean(values * values, dim=1, keepdim=True)
    return values * torch.rsqrt(variance + 1e-6) * gamma[None, :]


def apply_rope(
    qkv: torch.Tensor, positions: torch.Tensor, rope: fixed.RopeTable
) -> torch.Tensor:
    cosine_q15, sine_q15 = rope.get(positions)
    cosine = cosine_q15.to(torch.float32) / 32768.0
    sine = sine_q15.to(torch.float32) / 32768.0
    output = qkv.clone()

    q = output[:, : fixed.HIDDEN].reshape(
        -1, fixed.Q_HEADS, fixed.HEAD_DIM
    )
    q0 = q[:, :, : fixed.HEAD_DIM // 2].clone()
    q1 = q[:, :, fixed.HEAD_DIM // 2 :].clone()
    q[:, :, : fixed.HEAD_DIM // 2] = (
        q0 * cosine[:, None, :] - q1 * sine[:, None, :]
    )
    q[:, :, fixed.HEAD_DIM // 2 :] = (
        q1 * cosine[:, None, :] + q0 * sine[:, None, :]
    )

    key_begin = fixed.HIDDEN
    key_end = key_begin + fixed.KV_HEADS * fixed.HEAD_DIM
    k = output[:, key_begin:key_end].reshape(
        -1, fixed.KV_HEADS, fixed.HEAD_DIM
    )
    k0 = k[:, :, : fixed.HEAD_DIM // 2].clone()
    k1 = k[:, :, fixed.HEAD_DIM // 2 :].clone()
    k[:, :, : fixed.HEAD_DIM // 2] = (
        k0 * cosine[:, None, :] - k1 * sine[:, None, :]
    )
    k[:, :, fixed.HEAD_DIM // 2 :] = (
        k1 * cosine[:, None, :] + k0 * sine[:, None, :]
    )
    return output


def attention(
    qkv: torch.Tensor,
    positions: torch.Tensor,
    key_cache: torch.Tensor,
    value_cache: torch.Tensor,
) -> torch.Tensor:
    token_count = qkv.shape[0]
    q = qkv[:, : fixed.HIDDEN].reshape(
        token_count, fixed.Q_HEADS, fixed.HEAD_DIM
    )
    output = torch.empty_like(q)
    heads_per_kv = fixed.Q_HEADS // fixed.KV_HEADS
    scale = 1.0 / math.sqrt(fixed.HEAD_DIM)

    for query_index, position_tensor in enumerate(positions):
        position = int(position_tensor)
        for q_head in range(fixed.Q_HEADS):
            kv_head = q_head // heads_per_kv
            keys = key_cache[: position + 1, kv_head, :]
            scores = torch.matmul(
                keys, q[query_index, q_head, :]
            ) * scale
            probability = torch.softmax(scores, dim=0)
            output[query_index, q_head, :] = torch.sum(
                value_cache[: position + 1, kv_head, :]
                * probability[:, None],
                dim=0,
            )
    return output.reshape(token_count, fixed.HIDDEN)


class QuantizedFloatGenerator:
    def __init__(
        self,
        image: fp.ModelImage,
        rope: fixed.RopeTable,
        tokenizer: AutoTokenizer,
        max_tokens: int,
        report_layers: bool,
    ) -> None:
        self.image = image
        self.rope = rope
        self.tokenizer = tokenizer
        self.report_layers = report_layers
        self.key_cache = torch.zeros(
            (
                fixed.LAYERS,
                max_tokens,
                fixed.KV_HEADS,
                fixed.HEAD_DIM,
            ),
            dtype=torch.float32,
        )
        self.value_cache = torch.zeros_like(self.key_cache)

    def forward_tokens(
        self, token_ids: list[int], base_position: int
    ) -> torch.Tensor:
        positions = torch.arange(
            base_position, base_position + len(token_ids), dtype=torch.int64
        )
        hidden = embedding(self.image, token_ids)
        for layer_index, layer in enumerate(self.image.layout["layers"]):
            normalized = rmsnorm(
                self.image, hidden, int(layer["attn_norm_offset"])
            )
            qkv = linear(self.image, normalized, layer["qkv"])
            qkv = apply_rope(qkv, positions, self.rope)

            key_begin = fixed.HIDDEN
            key_end = key_begin + fixed.KV_HEADS * fixed.HEAD_DIM
            value_end = key_end + fixed.KV_HEADS * fixed.HEAD_DIM
            self.key_cache[
                layer_index,
                base_position : base_position + len(token_ids),
            ] = qkv[:, key_begin:key_end].reshape(
                -1, fixed.KV_HEADS, fixed.HEAD_DIM
            )
            self.value_cache[
                layer_index,
                base_position : base_position + len(token_ids),
            ] = qkv[:, key_end:value_end].reshape(
                -1, fixed.KV_HEADS, fixed.HEAD_DIM
            )

            context = attention(
                qkv,
                positions,
                self.key_cache[layer_index],
                self.value_cache[layer_index],
            )
            hidden += linear(self.image, context, layer["o"])
            normalized = rmsnorm(
                self.image, hidden, int(layer["ffn_norm_offset"])
            )
            gate_up = linear(self.image, normalized, layer["gate_up"])
            ffn = F.silu(gate_up[:, : fixed.INTERMEDIATE])
            ffn *= gate_up[:, fixed.INTERMEDIATE :]
            hidden += linear(self.image, ffn, layer["down"])

            if self.report_layers:
                print(
                    f"LAYER={layer_index:02d} min={float(hidden.min()):.6f} "
                    f"max={float(hidden.max()):.6f} "
                    f"mean_abs={float(hidden.abs().mean()):.6f}",
                    flush=True,
                )
        return rmsnorm(
            self.image,
            hidden,
            int(self.image.layout["final_norm_offset"]),
        )

    def next_token(self, hidden: torch.Tensor) -> tuple[int, list[int]]:
        logits = linear(self.image, hidden, self.image.layout["embedding"])[0]
        top = torch.topk(logits, 8).indices.tolist()
        return int(top[0]), [int(token) for token in top]

    def generate(
        self, prompt_ids: list[int], max_new_tokens: int
    ) -> tuple[list[int], list[list[int]]]:
        final_hidden = self.forward_tokens(prompt_ids, 0)[-1:]
        generated: list[int] = []
        top_history: list[list[int]] = []
        for index in range(max_new_tokens):
            token, top = self.next_token(final_hidden)
            generated.append(token)
            top_history.append(top)
            print(
                f"GENERATED index={index} token={token} "
                f"piece={self.tokenizer.decode([token])!r} "
                f"text={self.tokenizer.decode(generated)!r}",
                flush=True,
            )
            if (
                token == int(self.tokenizer.eos_token_id)
                or index + 1 == max_new_tokens
            ):
                break
            final_hidden = self.forward_tokens(
                [token], len(prompt_ids) + index
            )
        return generated, top_history


def main() -> None:
    global ACTIVATION_GROUP_SIZE
    args = parse_args()
    if args.threads <= 0:
        raise ValueError("--threads must be positive")
    if args.max_new_tokens <= 0:
        raise ValueError("--max-new-tokens must be positive")
    ACTIVATION_GROUP_SIZE = args.activation_group_size
    torch.set_num_threads(args.threads)

    tokenizer = AutoTokenizer.from_pretrained(
        args.tokenizer, local_files_only=True, trust_remote_code=False
    )
    prompt_ids = tokenizer.apply_chat_template(
        [{"role": "user", "content": args.prompt}],
        tokenize=True,
        add_generation_prompt=True,
    )
    image = fp.ModelImage(args.model, args.layout)
    rope = fixed.RopeTable(args.metadata)
    generator = QuantizedFloatGenerator(
        image,
        rope,
        tokenizer,
        len(prompt_ids) + args.max_new_tokens,
        args.report_layers,
    )

    print(f"PROMPT={args.prompt!r}")
    print(
        "ACTIVATION_INT8_GROUP="
        f"{args.activation_group_size if args.activation_group_size else 'disabled'}"
    )
    print(f"PROMPT_TOKENS={prompt_ids}")
    started = time.perf_counter()
    generated, top_history = generator.generate(
        prompt_ids, args.max_new_tokens
    )
    elapsed = time.perf_counter() - started
    text = tokenizer.decode(generated, skip_special_tokens=True).strip()
    expected = fixed.expected_tokens(args.reference, args.prompt)
    prefix = 0
    if expected is not None:
        for actual, reference in zip(generated, expected):
            if actual != reference:
                break
            prefix += 1

    print(f"RESULT_TOKEN_IDS={generated}")
    print(f"RESULT_TEXT={text!r}")
    print(f"REFERENCE_TOKEN_IDS={expected}")
    print(f"REFERENCE_PREFIX_MATCH={prefix}")
    print(f"TOP8_HISTORY={top_history}")
    print(f"ELAPSED_SECONDS={elapsed:.3f}")
    if not text or not any(character.isalnum() for character in text):
        raise RuntimeError(
            "quantized floating-point generation has no alphanumeric response"
        )
    if (
        args.require_reference
        and expected is not None
        and generated[0] != expected[0]
    ):
        raise RuntimeError(
            f"first token {generated[0]} does not match reference {expected[0]}"
        )
    print("QUANTIZED_FLOAT_GENERATION_PASS")


if __name__ == "__main__":
    main()
