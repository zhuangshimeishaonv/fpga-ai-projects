# Tiny LLM Golden Reference Runtime

This directory contains a complete, deterministic decoder-only Transformer inference runtime for the existing Tiny LLM export. The runtime is pure NumPy and never reads the PyTorch checkpoint.

## Inputs

By default the programs read these existing, immutable export artifacts:

```text
C:/Users/minga/Desktop/vps/tiny_llm/artifacts/int8_export/manifest.json
C:/Users/minga/Desktop/vps/tiny_llm/artifacts/int8_export/model.bin
C:/Users/minga/Desktop/vps/tiny_llm/artifacts/int8_export/tokenizer.json
```

The loader checks the manifest format, little-endian row-major layout, tensor bounds and alignment, quantization metadata, tokenizer/model vocabulary agreement, aliases, and the `model.bin` SHA256.

## Implemented Model

Each token executes the complete trained architecture:

1. UTF-8 byte tokenization and quantized embedding lookup.
2. Four pre-norm Transformer blocks.
3. RMSNorm.
4. Fused QKV projection, four heads, 32 values per head.
5. RoPE on adjacent even/odd Q and K elements.
6. Causal attention with an incremental K/V cache.
7. Attention output projection and residual add.
8. RMSNorm, gate/up projections, SwiGLU, down projection, residual add.
9. Final RMSNorm.
10. Tied embedding/LM-head projection and token selection.

The context limit is 256 tokens. The reference runtime rejects a prompt plus generation length beyond that limit instead of silently changing RoPE or cache semantics.

## Numeric Contract

`--mode int8` is the FPGA-oriented golden path:

- Exported embedding and linear weights remain signed INT8 with zero point 0.
- Every linear input is quantized with its calibrated manifest per-tensor scale.
- Every dot product is computed as signed `INT8 x INT8 -> INT32`.
- INT32 results are converted to FP32 with `input_scale * per_output_channel_weight_scale`.
- The tied LM head uses the exported embedding INT8 table and `lm_head.input` scale.

The following operations still use FP32:

- embedding row dequantization;
- RMSNorm, square/mean/rsqrt, and gamma multiplication;
- RoPE sine/cosine and rotation;
- attention score scaling, stable softmax, and value accumulation;
- K/V cache storage;
- SwiGLU SiLU and multiply;
- residual additions;
- linear result dequantization, final logits, and temperature sampling.

This is therefore a mixed INT8/INT32/FP32 hardware reference, not an integer-only network.

`--mode dequant` multiplies FP32 activations by dequantized exported INT8 weights. It is the software compatibility path used to compare the NumPy implementation with the original PyTorch architecture loaded from the export, not from a checkpoint.

## Commands

Use the existing project virtual environment:

```powershell
$python = 'C:/Users/minga/Desktop/vps/tiny-llm-fpga/.venv/Scripts/python.exe'
$runtime = 'C:/Users/minga/Desktop/vps/fpga_accel/05_runtime'

& $python "$runtime/cli.py" info
& $python "$runtime/cli.py" --mode int8 forward --prompt 'Once upon a time' --top-k 10
& $python "$runtime/cli.py" --mode int8 generate --prompt 'Once upon a time' --max-new-tokens 16
& $python "$runtime/generate_golden.py"
& $python "$runtime/run_tests.py"
```

For non-greedy but repeatable sampling, pass both `--temperature` and `--seed`. Greedy generation (`--temperature 0`) is independent of the seed.

## Golden Vectors

`generate_golden.py` creates `golden/golden_vectors.npz`, `golden/prompt.json`, and `golden/golden_manifest.json`. The archive includes:

- prompt and generated token IDs;
- logits for every generation step;
- last-prompt-token embedding, per-layer norms, RoPE Q, attention scores/probabilities, residuals, SwiGLU values, and outputs;
- each linear layer's quantized input, exact INT32 accumulator, weight scales, and dequantized output;
- final K/V caches for all four layers.

The manifest records every array's dtype/shape, the source model SHA256, the numeric contract, and the archive SHA256. These vectors are intended to be consumed stage by stage while replacing FP32 reference operators with FPGA fixed-point implementations.

## Tests

The tests validate artifact parsing and aliases, exact elementwise INT32 GEMV agreement, deterministic generation, complete K/V cache shapes, context enforcement, reproducible golden archives, and numerical agreement between `dequant` NumPy inference and the PyTorch model definition loaded only from `manifest.json` plus `model.bin`.
