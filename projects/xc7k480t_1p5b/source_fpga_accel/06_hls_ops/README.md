# Fixed-point Transformer HLS operators

This directory is independent from `01_hls` and the Vivado block design. It
contains the non-GEMV operators needed by the tiny decoder-only Transformer.
All tops target Vitis HLS 2022.2 and `xc7k480tffg1156-2` at 7.5 ns.

## Operators and memory interfaces

Each top uses AXI4 master ports for tensor data and AXI4-Lite for pointer,
length, scale, and start/done registers. Length checks happen before any AXI
access. Every tensor base address must be at least 16-byte aligned; the HLS
interface permits up to 128-bit widening. Because the tops accept arbitrary
runtime lengths and tails, Vitis HLS 2022.2 keeps the generated data ports at
their natural 16-bit width (32-bit for packed RoPE and INT32 accumulation).
They still issue sequential bursts; Vivado SmartConnect performs width
conversion when connected to the existing 128-bit memory fabric.

| Top | Operation | Runtime bound |
| --- | --- | --- |
| `rmsnorm_accel` | `y[i] = x[i] * gamma[i] / sqrt(mean(x^2)+eps)` | 1..2048 |
| `rope_accel` | Rotate packed adjacent feature pairs using supplied packed sin/cos pairs | tokens 1..256, even head dim 2..128 |
| `softmax_accel` | Stable max-subtracted softmax | 1..2048 |
| `swiglu_accel` | `SiLU(gate[i]) * up[i]` | 1..2048 |
| `elementwise_mul_accel` | Saturating elementwise multiply | 1..2048 |
| `residual_requant_accel` | Per-output-channel INT32 requantization plus scaled residual | 1..2048 |
| `causal_attention_accel` | Append K/V, QK scaling, causal softmax, and probability-value reduction for one decode token | 1..4 heads, 1..128 head dim, positions 0..255 |

## Fixed-point contract

| Quantity | Storage | Scale / range |
| --- | --- | --- |
| activations, RoPE input/output, residual | signed INT16 | Q6.10, `raw / 2^10` |
| RMSNorm gamma, residual scale | signed INT16 | Q2.14, `raw / 2^14` |
| RoPE sin/cos | signed INT16 | Q1.15, `raw / 2^15` |
| softmax logits | signed INT16 | Q8.8, `raw / 2^8` |
| softmax probabilities | unsigned INT16 | UQ0.16, `raw / 2^16` |
| GEMV accumulator | signed INT32 | integer accumulator from `01_hls` |

`residual_requant_accel` computes, independently for every output channel,
`sat16(round(accum * multiplier_q31[i] / 2^(31+right_shift[i])) +
round(residual * residual_scale_q14 / 2^14))`. The host derives the Q0.31
multiplier and right shift from the GEMV input/weight/output scales. Each
channel's parameters occupy one little-endian 64-bit word: multiplier in bits
`31:0`, right shift in bits `37:32`, and bits `63:38` reserved as zero. The IP
loads these words in one burst before starting the arithmetic pipeline.

`causal_attention_accel` is the incremental decoder attention kernel. It
appends the current K/V vector to token-major caches, computes scaled Q dot K
only over positions `0..position` (the causal mask), applies the same stable
fixed-point softmax, and reduces probabilities times V into one context vector.

## Approximations and error budget

- RMSNorm normalizes the Q12.20 mean-square into a `[1,2)` mantissa, reads a
  256-entry Q2.22 reciprocal-square-root ROM, then applies the power-of-two
  exponent with shifts and a Q1.16 `1/sqrt(2)` constant. Budget: max absolute
  Q6.10-domain error 0.012, RMSE 0.004.
- Softmax subtracts the vector maximum before exponentiation. `exp(-x)` is a
  257-entry Q0.24 ROM over `[0,16]`, step 1/16, with linear interpolation;
  smaller tails clamp to `exp(-16)`. A single Q30 reciprocal normalizes the
  vector. Budget: max probability error 0.00020.
- SwiGLU uses a 257-entry UQ0.16 sigmoid ROM over `[-8,8]`, step 1/16, with
  linear interpolation and endpoint clamping. Budget: max Q6.10-domain error
  0.012, RMSE 0.004.
- RoPE uses host-generated Q1.15 trigonometric tables; this keeps angle
  generation out of the datapath and permits the exact model RoPE base and
  position policy. Budget: 0.0011 max absolute error against quantized
  coefficients.
- Elementwise multiply and residual/requantization are checked bit-exactly.

The LUT source is generated deterministically by `tools/generate_luts.py`.
RoPE packs two adjacent INT16 values into one 32-bit word: bits `[15:0]` are
the even feature and bits `[31:16]` are the odd feature. Its trig word uses the
same layout for cosine and sine. This is byte-for-byte compatible with two
little-endian INT16 values in DDR and removes the two-read pipeline hazard.

## Build

Generate the checked-in ROM header, then run C simulation:

```bat
cd /d C:\Users\minga\Desktop\vps\fpga_accel\06_hls_ops
python tools\generate_luts.py
E:\vivado\Vitis_HLS\2022.2\bin\vitis_hls.bat -f run_csim.tcl
```

Synthesize and export all seven IP cores:

```bat
E:\vivado\Vitis_HLS\2022.2\bin\vitis_hls.bat -f build_all.tcl
```

Expected output IP archives are `output\<top>.zip`; reports are under each
`<top>_prj\solution1\syn\report` directory. The next integration step is to
assign each AXI4-Lite control segment and connect the AXI masters to the DDR
SmartConnect. That integration is intentionally outside this directory.

Measured CSim error and HLS synthesis results are recorded in `RESULTS.md`.
