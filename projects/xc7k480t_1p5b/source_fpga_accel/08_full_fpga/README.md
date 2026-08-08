# Full-FPGA Qwen inference engine

This directory is the hardware-first successor to the 16-lane GEMV baseline.
The accepted baseline remains unchanged while this engine is developed and
verified in isolation.

The decode block `wide_linear_4x16` consumes one 512-bit weight beat as four
output rows by sixteen input columns, or 64 signed INT8 MACs per cycle. The
prefill block `batch_linear_4x16x8` broadcasts the same weight beat across
eight token lanes and performs 512 MACs per cycle. Both layouts are matched to
the 64-byte AXI user word of the 72-bit ECC DDR3 channel.

## Weight tile layout

For every group of four output rows and every group of sixteen input columns,
one 512-bit word is stored as follows:

```text
byte [row_lane * 16 + k_lane] = W[row_base + row_lane][k_base + k_lane]
```

Rows are padded to four and columns are padded to sixteen. Padding bytes are
zero. Inputs use a separate 128-bit port with 16 consecutive INT8 values per
word, avoiding a dynamic 512-to-128 selector. Outputs are packed as sixteen
consecutive INT32 values per 512-bit word.

## Build

```bat
E:\vivado\Vitis_HLS\2022.2\bin\vitis_hls.bat -f build_wide_linear.tcl
E:\vivado\Vitis_HLS\2022.2\bin\vitis_hls.bat -f build_batch_linear.tcl
E:\vivado\Vitis_HLS\2022.2\bin\vitis_hls.bat -f run_qwen2g_csim.tcl
E:\vivado\Vitis_HLS\2022.2\bin\vitis_hls.bat -f build_qwen2g_decode.tcl
E:\vivado\Vitis_HLS\2022.2\bin\vitis_hls.bat -f run_qwen2g_generate_csim.tcl
E:\vivado\Vitis_HLS\2022.2\bin\vitis_hls.bat -f build_qwen2g_generate.tcl
```

Expected outputs:

- C simulation prints `WIDE_LINEAR_CSIM_PASS`.
- HLS reports are under `wide_linear_prj\solution1\syn\report`.
- The exported IP is `output\wide_linear_4x16.zip`.
- Batch C simulation prints `BATCH_LINEAR_CSIM_PASS`.
- The batch IP is `output\batch_linear_4x16x8.zip`.
- Decoder-kernel C simulation prints `QWEN2G_DECODE_KERNEL_CSIM_PASS`.
- The full one-token decoder IP is `output\qwen2g_decode_token.zip`.
- Persistent-controller C simulation prints
  `QWEN2G_PERSISTENT_CONTROLLER_CSIM_PASS`.
- The persistent prompt/generation IP is `output\qwen2g_generate.zip`.

The persistent `qwen2g_generate` synthesis satisfies all loop constraints and
estimates 7.015 ns against the 7.5 ns target (142.55 MHz). It uses 1,099 DSPs,
740 BRAM18s, 101,386 FFs, and 198,854 LUTs. The 8-token batch-linear weight
loop retains 512 INT8 MACs per cycle. Four physical lanes are reused across
two token groups for RMSNorm, residual, SwiGLU, and Attention, preventing those
operators from being duplicated eight times.

## Architectural boundary

The final top level accepts a prompt-token buffer and a generation command. It
keeps layer scheduling, KV-cache updates, normalization, RoPE, GQA
attention, SwiGLU, residuals, LM-head argmax, and token generation in FPGA
logic. The host remains responsible only for the tokenizer/chat template,
loading the packed model, starting a request, and reading generated token IDs.
