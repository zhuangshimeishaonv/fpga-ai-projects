from __future__ import annotations

import hashlib
import json
import math
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Literal

import numpy as np


NumericMode = Literal["dequant", "int8"]


@dataclass(frozen=True)
class ModelConfig:
    vocab_size: int
    d_model: int
    n_layer: int
    n_head: int
    ffn_dim: int
    block_size: int
    rope_base: float
    rms_eps: float
    tie_embeddings: bool
    bias: bool

    @property
    def head_dim(self) -> int:
        return self.d_model // self.n_head


@dataclass(frozen=True)
class QuantizedTensor:
    name: str
    qvalue: np.ndarray
    scales: np.ndarray

    def dequantize(self) -> np.ndarray:
        shape = (self.scales.size,) + (1,) * (self.qvalue.ndim - 1)
        return self.qvalue.astype(np.float32) * self.scales.reshape(shape)


@dataclass
class KVCache:
    key: np.ndarray
    value: np.ndarray

    @property
    def length(self) -> int:
        return int(self.key.shape[1])


@dataclass
class RuntimeState:
    layers: list[KVCache]
    token_count: int = 0


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _as_f32(value: np.ndarray | float) -> np.ndarray:
    return np.asarray(value, dtype=np.float32)


class ExportedModel:
    """Validated view of manifest.json, model.bin, and tokenizer.json."""

    def __init__(self, artifact_dir: str | Path, verify_hash: bool = True):
        self.artifact_dir = Path(artifact_dir).resolve()
        self.manifest_path = self.artifact_dir / "manifest.json"
        self.model_path = self.artifact_dir / "model.bin"
        self.tokenizer_path = self.artifact_dir / "tokenizer.json"
        self.manifest = json.loads(self.manifest_path.read_text(encoding="utf-8"))
        self.tokenizer = json.loads(self.tokenizer_path.read_text(encoding="utf-8"))
        self._validate_metadata(verify_hash)
        self.config = ModelConfig(**self.manifest["model_config"])
        self._blob = self.model_path.read_bytes()
        self.entries = {entry["name"]: entry for entry in self.manifest["tensors"]}
        self.aliases = dict(self.manifest.get("aliases", {}))
        self.activation_scales = {
            name: np.float32(spec["scale_f32"])
            for name, spec in self.manifest["activation_scales"].items()
        }
        self.tensors: dict[str, np.ndarray | QuantizedTensor] = {}
        self._load_tensors()

    def _validate_metadata(self, verify_hash: bool) -> None:
        if self.manifest.get("format") != "tiny_llm_tensor_manifest_v1":
            raise ValueError(f"unsupported manifest format: {self.manifest.get('format')!r}")
        if self.manifest.get("endianness") != "little":
            raise ValueError("only little-endian exports are supported")
        if self.tokenizer.get("type") != "utf8_byte_fixed_vocab":
            raise ValueError(f"unsupported tokenizer type: {self.tokenizer.get('type')!r}")
        config = self.manifest["model_config"]
        if int(self.tokenizer["vocab_size"]) != int(config["vocab_size"]):
            raise ValueError("tokenizer and model vocab_size differ")
        if int(config["d_model"]) % int(config["n_head"]) != 0:
            raise ValueError("d_model must be divisible by n_head")
        if (int(config["d_model"]) // int(config["n_head"])) % 2 != 0:
            raise ValueError("RoPE requires an even head dimension")
        if verify_hash:
            actual = _sha256(self.model_path)
            expected = str(self.manifest["model_sha256"]).lower()
            if actual.lower() != expected:
                raise ValueError(f"model.bin SHA256 mismatch: expected {expected}, got {actual}")

    def _load_tensors(self) -> None:
        alignment = int(self.manifest["alignment"])
        for entry in self.manifest["tensors"]:
            name = entry["name"]
            shape = tuple(int(item) for item in entry["shape"])
            count = math.prod(shape)
            offset = int(entry["offset"])
            size = int(entry["size_bytes"])
            if offset % alignment != 0 or offset + size > len(self._blob):
                raise ValueError(f"invalid bounds/alignment for tensor {name}")
            if entry["layout"] != "row_major":
                raise ValueError(f"unsupported layout for tensor {name}: {entry['layout']}")
            if entry["dtype"] == "int8":
                qvalue = np.frombuffer(
                    self._blob, dtype=np.int8, count=count, offset=offset
                ).reshape(shape).copy()
                quant = entry["quantization"]
                if quant["scheme"] != "symmetric_int8_per_output_channel":
                    raise ValueError(f"unsupported quantization for tensor {name}")
                if int(quant["zero_point"]) != 0 or int(quant["quantized_dimension"]) != 0:
                    raise ValueError(f"unsupported zero point/dimension for tensor {name}")
                scale_count = int(quant["scale_shape"][0])
                scales = np.frombuffer(
                    self._blob,
                    dtype="<f4",
                    count=scale_count,
                    offset=int(quant["scale_offset"]),
                ).copy()
                if scales.size != shape[0] or not np.all(np.isfinite(scales)) or np.any(scales <= 0):
                    raise ValueError(f"invalid scales for tensor {name}")
                self.tensors[name] = QuantizedTensor(name, qvalue, scales)
            elif entry["dtype"] == "float32":
                value = np.frombuffer(
                    self._blob, dtype="<f4", count=count, offset=offset
                ).reshape(shape).copy()
                self.tensors[name] = value
            else:
                raise ValueError(f"unsupported dtype for tensor {name}: {entry['dtype']}")
        for alias, target in self.aliases.items():
            if target not in self.tensors:
                raise ValueError(f"alias {alias} targets missing tensor {target}")
            self.tensors[alias] = self.tensors[target]

    def quantized(self, name: str) -> QuantizedTensor:
        tensor = self.tensors[name]
        if not isinstance(tensor, QuantizedTensor):
            raise TypeError(f"{name} is not an INT8 tensor")
        return tensor

    def float_tensor(self, name: str) -> np.ndarray:
        tensor = self.tensors[name]
        if isinstance(tensor, QuantizedTensor):
            return tensor.dequantize()
        return tensor.copy()

    def encode(self, text: str) -> list[int]:
        return list(text.encode("utf-8"))

    def decode(self, tokens: list[int]) -> str:
        data = bytes(int(token) for token in tokens if 0 <= int(token) < 256)
        return data.decode("utf-8", errors="replace")


class TinyLLMRuntime:
    """Pure NumPy decoder-only runtime loaded exclusively from export artifacts."""

    def __init__(
        self,
        artifact_dir: str | Path,
        mode: NumericMode = "int8",
        verify_hash: bool = True,
    ):
        if mode not in ("dequant", "int8"):
            raise ValueError(f"unsupported numeric mode: {mode}")
        self.model = ExportedModel(artifact_dir, verify_hash=verify_hash)
        self.config = self.model.config
        self.mode: NumericMode = mode

    def new_state(self) -> RuntimeState:
        shape = (self.config.n_head, 0, self.config.head_dim)
        return RuntimeState(
            [
                KVCache(np.empty(shape, dtype=np.float32), np.empty(shape, dtype=np.float32))
                for _ in range(self.config.n_layer)
            ]
        )

    @staticmethod
    def _quantize_activation(x: np.ndarray, scale: np.float32) -> np.ndarray:
        return np.clip(np.rint(x / scale), -127, 127).astype(np.int8)

    def linear(
        self,
        module_name: str,
        x: np.ndarray,
        *,
        weight_name: str | None = None,
        trace: dict[str, Any] | None = None,
    ) -> np.ndarray:
        x = _as_f32(x)
        weight_name = weight_name or f"{module_name}.weight"
        weight = self.model.quantized(weight_name)
        if x.shape[-1] != weight.qvalue.shape[1]:
            raise ValueError(
                f"{module_name}: input width {x.shape[-1]} != weight width {weight.qvalue.shape[1]}"
            )
        if self.mode == "dequant":
            output = np.matmul(x, weight.dequantize().T).astype(np.float32)
            if trace is not None:
                trace[module_name] = {
                    "numeric_path": "float32 activation x dequantized INT8 weight -> float32",
                    "output": output.copy(),
                }
            return output

        scale_name = f"{module_name}.input"
        if scale_name not in self.model.activation_scales:
            raise KeyError(f"missing activation scale {scale_name}")
        input_scale = self.model.activation_scales[scale_name]
        qinput = self._quantize_activation(x, input_scale)
        accumulator = np.matmul(
            qinput.astype(np.int32), weight.qvalue.astype(np.int32).T
        ).astype(np.int32)
        output = (
            accumulator.astype(np.float32)
            * input_scale
            * weight.scales
        ).astype(np.float32)
        if trace is not None:
            trace[module_name] = {
                "numeric_path": "INT8 x INT8 -> INT32 -> float32 dequantize",
                "input_scale": float(input_scale),
                "weight_scales": weight.scales.copy(),
                "qinput": qinput.copy(),
                "accumulator": accumulator.copy(),
                "output": output.copy(),
            }
        return output

    def _embedding(self, token_id: int) -> np.ndarray:
        if not 0 <= token_id < self.config.vocab_size:
            raise ValueError(f"token {token_id} outside vocabulary")
        table = self.model.quantized("token_embedding.weight")
        return (table.qvalue[token_id].astype(np.float32) * table.scales[token_id]).astype(np.float32)

    def _rms_norm(self, x: np.ndarray, weight_name: str) -> np.ndarray:
        weight = self.model.float_tensor(weight_name)
        mean_square = np.mean(np.square(x, dtype=np.float32), dtype=np.float32)
        inv_rms = np.float32(1.0) / np.sqrt(mean_square + np.float32(self.config.rms_eps))
        return (x * inv_rms * weight).astype(np.float32)

    def _apply_rope(self, x: np.ndarray, position: int) -> np.ndarray:
        indices = np.arange(0, self.config.head_dim, 2, dtype=np.float32)
        inv_freq = np.float32(1.0) / np.power(
            np.float32(self.config.rope_base), indices / np.float32(self.config.head_dim)
        )
        angles = np.float32(position) * inv_freq
        cos = np.cos(angles).astype(np.float32)
        sin = np.sin(angles).astype(np.float32)
        even = x[:, 0::2]
        odd = x[:, 1::2]
        output = np.empty_like(x, dtype=np.float32)
        output[:, 0::2] = even * cos - odd * sin
        output[:, 1::2] = even * sin + odd * cos
        return output

    @staticmethod
    def _softmax(x: np.ndarray) -> np.ndarray:
        shifted = (x - np.max(x, axis=-1, keepdims=True)).astype(np.float32)
        exp = np.exp(shifted).astype(np.float32)
        return (exp / np.sum(exp, axis=-1, keepdims=True, dtype=np.float32)).astype(np.float32)

    def forward_token(
        self,
        token_id: int,
        state: RuntimeState | None = None,
        *,
        capture: bool = False,
    ) -> tuple[np.ndarray, RuntimeState, dict[str, Any] | None]:
        state = self.new_state() if state is None else state
        if len(state.layers) != self.config.n_layer:
            raise ValueError("state layer count does not match model")
        if state.token_count >= self.config.block_size:
            raise ValueError(
                f"context limit {self.config.block_size} reached; start a new state with a shorter prompt"
            )
        trace: dict[str, Any] | None = {
            "token_id": int(token_id),
            "position": int(state.token_count),
            "embedding": None,
            "layers": [],
            "linears": {},
        } if capture else None
        x = self._embedding(int(token_id))
        if trace is not None:
            trace["embedding"] = x.copy()

        new_layers: list[KVCache] = []
        for layer_index in range(self.config.n_layer):
            prefix = f"blocks.{layer_index}"
            old_cache = state.layers[layer_index]
            if old_cache.length != state.token_count:
                raise ValueError(f"layer {layer_index} cache length does not match token_count")
            linear_trace = trace["linears"] if trace is not None else None
            attn_norm = self._rms_norm(x, f"{prefix}.attn_norm.weight")
            qkv = self.linear(f"{prefix}.attn.qkv", attn_norm, trace=linear_trace)
            q, k, v = np.split(qkv, 3)
            q = self._apply_rope(q.reshape(self.config.n_head, self.config.head_dim), state.token_count)
            k = self._apply_rope(k.reshape(self.config.n_head, self.config.head_dim), state.token_count)
            v = v.reshape(self.config.n_head, self.config.head_dim).astype(np.float32)
            key = np.concatenate((old_cache.key, k[:, None, :]), axis=1)
            value = np.concatenate((old_cache.value, v[:, None, :]), axis=1)
            scores = np.einsum("hd,hsd->hs", q, key, optimize=False).astype(np.float32)
            scores = (scores / np.float32(math.sqrt(self.config.head_dim))).astype(np.float32)
            attention_probs = self._softmax(scores)
            attended = np.einsum("hs,hsd->hd", attention_probs, value, optimize=False).astype(np.float32)
            attn_out = self.linear(
                f"{prefix}.attn.proj", attended.reshape(self.config.d_model), trace=linear_trace
            )
            after_attn = (x + attn_out).astype(np.float32)
            ffn_norm = self._rms_norm(after_attn, f"{prefix}.ffn_norm.weight")
            gate = self.linear(f"{prefix}.ffn.gate", ffn_norm, trace=linear_trace)
            up = self.linear(f"{prefix}.ffn.up", ffn_norm, trace=linear_trace)
            silu_gate = (gate / (np.float32(1.0) + np.exp(-gate).astype(np.float32))).astype(np.float32)
            swiglu = (silu_gate * up).astype(np.float32)
            ffn_out = self.linear(f"{prefix}.ffn.down", swiglu, trace=linear_trace)
            x = (after_attn + ffn_out).astype(np.float32)
            new_layers.append(KVCache(key, value))
            if trace is not None:
                trace["layers"].append(
                    {
                        "attn_norm": attn_norm.copy(),
                        "q_rope": q.copy(),
                        "key_cache": key.copy(),
                        "value_cache": value.copy(),
                        "attention_scores": scores.copy(),
                        "attention_probs": attention_probs.copy(),
                        "attn_out": attn_out.copy(),
                        "after_attn_residual": after_attn.copy(),
                        "ffn_norm": ffn_norm.copy(),
                        "gate": gate.copy(),
                        "up": up.copy(),
                        "swiglu": swiglu.copy(),
                        "ffn_out": ffn_out.copy(),
                        "block_output": x.copy(),
                    }
                )

        final_norm = self._rms_norm(x, "final_norm.weight")
        logits = self.linear(
            "lm_head",
            final_norm,
            weight_name="lm_head.weight",
            trace=trace["linears"] if trace is not None else None,
        )
        if trace is not None:
            trace["final_norm"] = final_norm.copy()
            trace["logits"] = logits.copy()
        return logits, RuntimeState(new_layers, state.token_count + 1), trace

    def prefill(
        self,
        tokens: list[int],
        state: RuntimeState | None = None,
        *,
        capture_last: bool = False,
    ) -> tuple[np.ndarray, RuntimeState, dict[str, Any] | None]:
        if not tokens:
            raise ValueError("prompt must contain at least one token")
        state = self.new_state() if state is None else state
        if state.token_count + len(tokens) > self.config.block_size:
            raise ValueError(
                f"prompt would exceed context limit {self.config.block_size}: "
                f"{state.token_count} + {len(tokens)}"
            )
        logits = np.empty((self.config.vocab_size,), dtype=np.float32)
        trace = None
        for index, token_id in enumerate(tokens):
            logits, state, trace = self.forward_token(
                int(token_id), state, capture=capture_last and index == len(tokens) - 1
            )
        return logits, state, trace

    def generate(
        self,
        prompt_tokens: list[int],
        max_new_tokens: int,
        *,
        temperature: float = 0.0,
        seed: int = 20260719,
        capture_first: bool = False,
    ) -> tuple[list[int], list[np.ndarray], RuntimeState, dict[str, Any] | None]:
        if max_new_tokens < 0:
            raise ValueError("max_new_tokens must be non-negative")
        if len(prompt_tokens) + max_new_tokens > self.config.block_size:
            raise ValueError(
                f"prompt ({len(prompt_tokens)}) + generation ({max_new_tokens}) exceeds "
                f"context limit {self.config.block_size}"
            )
        logits, state, first_trace = self.prefill(prompt_tokens, capture_last=capture_first)
        output = list(prompt_tokens)
        step_logits: list[np.ndarray] = []
        rng = np.random.default_rng(seed)
        for _ in range(max_new_tokens):
            step_logits.append(logits.copy())
            if temperature == 0.0:
                next_token = int(np.argmax(logits))
            elif temperature > 0.0:
                probs = self._softmax(logits / np.float32(temperature))
                next_token = int(rng.choice(self.config.vocab_size, p=probs.astype(np.float64)))
            else:
                raise ValueError("temperature must be non-negative")
            output.append(next_token)
            logits, state, _ = self.forward_token(next_token, state)
        return output, step_logits, state, first_trace

    def numeric_contract(self) -> dict[str, Any]:
        return {
            "mode": self.mode,
            "int8_int32": [
                "linear inputs quantized with manifest calibrated per-tensor scale",
                "linear and tied LM-head weights use exported per-output-channel INT8 values",
                "linear dot products accumulate exactly in signed INT32",
            ] if self.mode == "int8" else [],
            "float32": [
                "INT32 linear outputs dequantized with input_scale * weight_scale",
                "embedding row dequantization",
                "RMSNorm and learned gamma",
                "RoPE sin/cos rotation",
                "causal attention scores, softmax, and weighted value sum",
                "KV cache storage",
                "SwiGLU (SiLU and multiply)",
                "residual additions",
                "final logits and sampling probabilities",
            ],
            "not_integer_only": True,
        }


def default_artifact_dir() -> Path:
    return Path(__file__).resolve().parents[2] / "tiny_llm" / "artifacts" / "int8_export"
