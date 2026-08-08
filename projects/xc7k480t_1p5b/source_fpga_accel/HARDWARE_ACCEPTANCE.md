# XC7K480T Tiny LLM hardware acceptance

Date: 2026-07-19

## Build

- Bitstream: `E:\accelerator\project_1_c0_fallback\output\design_1_wrapper_c0_fallback_gemv_x4.bit`
- SHA256: `176604acd8aa37c3a98172ff687bda81bc505ab4b2f4ab951359a50e1aa6b429`
- Vivado: 2022.2
- FPGA: `xc7k480tffg1156-2`
- PCIe: Gen2 x4, XDMA device ID 7024
- Final WNS: +0.548 ns
- Final WHS: +0.006 ns
- Failed or unrouted nets: 0
- DRC errors: 0

## Memory result

The design exposes two 2 GiB windows, but the physical card's second DDR
channel does not calibrate. The same C1 timeout was independently reproduced
with the manufacturer's reference bitstream, so it is not caused by the GEMV
logic or this address-map modification.

Status register `0x100300000` returned `0xcd`:

- C0 calibration complete: 1
- C1 calibration complete: 0
- C0/C1 MMCM locked: 1/1
- C0/C1 UI reset asserted: 0/0
- C0/C1 AXI reset released: 1/1

Accepted C0 tests:

- 4 KiB verify at `0x00000000`: passed
- 4 KiB verify at `0x40000000`: passed
- 4 KiB verify at `0x7ffff000`: passed
- 64 MiB verify at `0x10000000`: passed
- 256 MiB, five-iteration benchmark at `0x20000000`: passed
- H2C: 1316.15 MiB/s
- C2H: 621.61 MiB/s, read data verified

The accepted runtime therefore uses C0 only:

- Model: `0x00100000`, 1,180,160 bytes
- INT8 input buffer: `0x01000000`
- INT32 output buffer: `0x01100000`

## Accelerator result

A real exported 384 x 128 INT8 matrix at weight address `0x00162000` was
executed by the FPGA. All 384 INT32 accumulator values matched the software
golden file exactly.

Complete hybrid decoder inference also passed:

- Prompt: `Once upon a time`
- Generated text: `Once upon a time t`
- FPGA GEMV calls: 378
- Wall-clock inference time: 20.185 seconds

The FPGA executes all linear projections and the tied LM head. Windows executes
RMSNorm, RoPE, causal attention and softmax, KV-cache management, SwiGLU,
residual additions, dequantization, tokenization, and deterministic sampling.
