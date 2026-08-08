# XC7K480T LLM accelerator project guide

> Historical note: this guide records the project state on 2026-07-19. For
> the current verified state, artifact hashes, known numerical mismatch and
> restore procedure, read `CURRENT_STATE.md` and `RESTORE_GUIDE.md` first.

This document describes the project as it exists on 2026-07-19. It separates
source files from generated build products and, more importantly, separates
the accepted tiny-model baseline from the in-progress full-FPGA Qwen2.5 1.5B
design.

## 1. The project in one picture

```text
Host tokenizer and model loader
        |
        | XDMA H2C/C2H and AXI4-Lite
        v
PCIe XDMA IP ---- control/status registers
        |
        v
AXI SmartConnect ---- MIG DDR3 channel 0 ---- model, KV cache, activations
        |
        +---- accepted INT8 GEMV IP (01_hls)
        |
        +---- prototype fixed-point operators (06_hls_ops)
        |
        `---- current fused Qwen decoder IP (08_full_fpga)
```

There are two development lines:

1. `01_hls` through `07_host_runtime` form the accepted 1.115M-parameter
   hybrid baseline. The FPGA performs all linear GEMVs; Windows performs the
   remaining Transformer operations. This path has been tested on the card.
2. `08_full_fpga` and `09_large_model` form the current main line. A trained
   Qwen2.5-1.5B-Instruct adapter has been merged and quantized for the working
   2 GiB DDR channel. The persistent HLS engine includes 8-token prefill,
   complete 28-layer decode, KV-cache management, and LM-head argmax. Its BD
   integration is validated; routed timing and physical-card inference are the
   remaining acceptance gates.

## 2. Root files

### `RELEASE_README.md`

Operator instructions for the accepted tiny-model release. It records the
manual programming sequence, the C0-only safety boundary, and the accepted
PCIe, DDR, GEMV, and inference results.

### `HARDWARE_ACCEPTANCE.md`

The immutable acceptance record for the recovery design. It identifies the
accepted bitstream, SHA-256, timing, DDR landmarks, bandwidth, real-weight
GEMV result, and end-to-end inference result.

### `package_release.ps1`

Packages the accepted baseline into a release tree. It copies source/runtime
artifacts and the accepted bitstream; it does not program or reboot the card.

### `inspect_hls_ip.tcl` and `.inspect_hls_ip/`

A Vivado inspection helper and its temporary project. They verify that an HLS
ZIP is a usable IP catalog entry. The hidden directory is generated scratch
data and is not source.

### `.Xil/`

Vivado/Vitis process cache and temporary state. It can be regenerated and is
not part of the design contract.

## 3. `01_hls`: accepted INT8 GEMV baseline

- `src/int8_gemv.h`: C interface and HLS data types.
- `src/int8_gemv.cpp`: 16-lane signed INT8 by INT8 GEMV with exact INT32
  accumulation. Inputs and each matrix row are padded to 16 columns.
- `tb/int8_gemv_tb.cpp`: C simulation cases, including non-multiple-of-16
  tails.
- `build_hls.tcl`: creates the Vitis HLS 2022.2 project, runs CSim and
  synthesis, then exports an IP catalog ZIP.
- `output/int8_gemv_accel.zip`: the reusable Vivado IP.
- `int8_gemv_prj/`: generated HLS project, RTL, reports, simulation output,
  and packaged IP directory.
- `vitis_hls.log`: tool transcript.

This is deliberately only a matrix-vector engine. It has no Transformer
scheduler, attention, nonlinear function, or tokenizer.

## 4. `02_memory`: original sparse 4 GiB memory image

- `ddr_layout.json`: original two-channel map: C0 at `0x00000000` and C1 at
  `0x80000000`, each 2 GiB.
- `build_ddr_image.py`: validates the old tiny-model export and creates a
  binary header, tensor descriptors, model segment, tokenizer segment, and a
  sparse load plan.
- `test_ddr_image.py`: verifies bounds, alignment, hashes, and descriptors.
- `output/header_*.bin`, `tensor_table_*.bin`, `manifest_*.json`,
  `tokenizer_*.json`, and `model_*.bin`: address-tagged load segments.
- `output/load_plan.json`: tells the host which file to write to which DDR
  address.

This directory describes the original ideal 4 GiB layout. The physical C1
channel does not calibrate, so the accepted runtime remaps active buffers to
C0. The new Qwen design uses the separate layout in `09_large_model`.

## 5. `03_vivado`: PCIe, DDR, integration, and bitstream scripts

This directory contains both the accepted build scripts and earlier
experiments. The important groups are:

### Inspection scripts

- `probe_xdma_x4.tcl`, `query_xdma_properties.tcl`: read XDMA configuration.
- `inspect_reset_topology.tcl`: traces clock/reset connections.
- `compare_vendor_ddr_topology.tcl`: compares our MIG topology with the vendor
  project.
- `probe_c0_fallback_mapping.tcl`: reconstructs and audits C0 address mapping.
- `probe_mig_debug_capability.tcl`: records the board-preset MIG properties,
  pins, interfaces, and generated `.prj` location without synthesis or
  programming. It established that the preset has `Debug_En=Disable`.
- `probe_qwen2g_c0_integration.tcl`: builds only the new Qwen BD and proves
  that all five accelerator masters see exactly one 2 GiB C0 segment.
- Corresponding `.log`, `.jou`, and `.backup.*` files are generated tool
  transcripts, not inputs.

### Integration scripts

- `configure_xdma_x4.tcl`: changes the endpoint to PCIe Gen2 x4.
- `integrate_gemv.tcl`: imports the `01_hls` IP, connects its AXI masters and
  AXI-Lite control interface, then assigns addresses.
- `integrate_transformer_ops.tcl`: experimental integration of the separate
  `06_hls_ops` IPs. It is an intermediate architecture, not the current fused
  Qwen decoder.
- `exclude_gemv_segments.tcl`: removes invalid address visibility from HLS
  masters.
- `configure_qwen2g_c0_bd.tcl`: shared current-main-line BD constructor. It
  replaces the old GEMV with `qwen2g_generate`, configures SmartConnect as six
  inputs/six outputs/three clock domains, applies vendor-style MIG resets,
  adds status GPIO, and enforces C0-only Qwen addressing.

### Build scripts

- `build_ddr_resetfix_gemv_x4.tcl`: canonical isolated rebuild. It recreates
  the BD from exported Tcl, applies vendor-style per-MIG reset handling, adds
  the eight-bit MIG status GPIO, synthesizes, implements, checks WNS/WHS, and
  writes a bitstream.
- `build_c0_fallback_gemv_x4.tcl`: wrapper selecting the working C0 map. This
  produced the accepted recovery bitstream and must remain unchanged.
- `build_gemv_bitstream.tcl`, `build_gemv_x4_bitstream.tcl`,
  `build_vendor_reset_gemv_x4.*`, `build_ddr_resetfix_perst_gemv_x4.*`, and
  `build_ddr_status_debug_gemv_x4.*`: historical build variants and logs.
- `build_full_llm_bitstream.tcl`: older build driver for the separate-operator
  experiment. It does not yet integrate `qwen2g_decode_token.zip` and is not
  the final large-model build script.
- `build_qwen2g_c0_bitstream.tcl`: current isolated large-model build. It
  generates the wrapper, runs synthesis and implementation, writes utilization,
  timing, DRC, and clock-interaction reports, and publishes a bitstream only
  when both WNS and WHS are non-negative. OOC concurrency is capped at two so
  one heavy worker can overlap a light IP without recreating the eight-worker
  memory failure or starving another workstation build. It never programs the
  board.
- `audit_resetfix_timing.tcl`: timing and implementation audit helper.
- `mig_reset_cdc.xdc`: reset-domain timing constraints.

### Vendor memory test

`vendor_memtest/` contains the manufacturer's reference Vivado project,
sources, probe scripts, and `test_vendor_4g.ps1`. It is the independent control
experiment showing that DDR channel C1 also fails outside our accelerator
design.

The accepted bitstream itself lives outside this source tree at
`E:\accelerator\project_1_c0_fallback\output\design_1_wrapper_c0_fallback_gemv_x4.bit`.

## 6. `04_host`: native Windows GEMV test

- `gemv_host.c`: enumerates the XDMA device with SetupAPI, opens `h2c_0` and
  `c2h_0`, writes the HLS control registers at `0x100200000`, starts the core,
  waits for `ap_done`, reads INT32 output, and compares it exactly.
- `xdma_public.h`: XDMA device-interface GUID shared with the driver.
- `build.bat`: MSVC build command.
- `make_hardware_test.py`: extracts a real quantized model matrix, input, and
  expected INT32 result.
- `test_vector/`: generated binary input and golden result plus `job.json`.
- `deploy_and_test.ps1`: remote deployment and DDR/GEMV acceptance flow.

This tool tests one GEMV command. It is not a chat application.

## 7. `05_runtime`: software golden model

- `runtime.py`: complete NumPy decoder for the original four-layer tiny LLM.
  It loads the quantized export, implements tokenizer-visible inference,
  RMSNorm, QKV, RoPE, causal attention, KV cache, SwiGLU, residuals, LM head,
  and sampling.
- `cli.py`: `info`, `forward`, and `generate` command-line interface.
- `generate_golden.py`: records stage-by-stage arrays for hardware comparison.
- `golden/`: deterministic token IDs, logits, intermediate vectors, exact
  INT32 GEMV accumulators, and manifest hashes.
- `tests/test_runtime.py` and `run_tests.py`: model parser, numerical,
  determinism, cache, and context tests.
- `requirements.txt`: Python dependencies.
- `__pycache__/`: generated Python bytecode, not source.

This is the numerical oracle: hardware should match it stage by stage.

## 8. `06_hls_ops`: separate fixed-point Transformer operators

- `src/transformer_ops.h/.cpp`: seven HLS tops: RMSNorm, RoPE, softmax,
  SwiGLU, elementwise multiply, residual requantization, and one-token causal
  attention.
- `src/approx_luts.h`: generated fixed-point lookup tables for reciprocal
  square root, exponential, and sigmoid.
- `tools/generate_luts.py`: deterministic LUT generator.
- `tb/transformer_ops_tb.cpp`: CSim numerical comparison and error budgets.
- `run_csim.tcl`: runs all software-level HLS tests.
- `build_all.tcl` and `build_residual_requant.tcl`: synthesize/package IPs.
- `output/*.zip`: seven packaged operator IPs.
- `*_prj/` and `transformer_ops_csim_prj/`: generated HLS projects and reports.
- `RESULTS.md`: measured errors, II, estimated timing, and utilization.

These IPs proved the fixed-point formulas, but dispatching many independent
kernels from the host is too software-like for the final design. Their logic
is being fused into the persistent engine in `08_full_fpga`.

## 9. `07_host_runtime`: accepted hybrid hardware runtime

- `hardware_runtime.py`: subclasses the NumPy runtime and replaces every
  linear layer with an invocation of the FPGA GEMV executable. It validates
  that model/input/output regions stay inside working DDR C0.
- `hardware_cli.py`: chat/generation command-line entry point.
- `test_hardware_runtime.py`: substitutes NumPy matrix multiplication for XDMA
  and checks all FPGA transaction contracts without hardware.
- `deploy_remote.ps1`: deploys runtime files to the remote Windows host.
- `run_c0_acceptance.ps1`: checks endpoint, MIG status, DDR, real-weight GEMV,
  call count, and complete tiny-model inference.
- `__pycache__/`: generated bytecode.

This is the path that produced the accepted `Once upon a time t` result. The
weak dialogue output comes from the tiny model quality, not a failed GEMV.

## 10. `08_full_fpga`: current hardware-first Qwen engine

### Parallel linear engines

- `src/wide_linear.h/.cpp`: decode engine with `M_PAR=4`, `K_PAR=16`. One
  512-bit weight beat contains four rows by sixteen columns, so the circuit
  performs 64 INT8 MACs per cycle and matches one C0 DDR beat.
- `tb/wide_linear_tb.cpp`, `build_wide_linear.tcl`, and
  `output/wide_linear_4x16.zip`: tests, build, and packaged IP.
- `src/batch_linear.h/.cpp`: prefill engine adds `T_PAR=8`, broadcasting one
  weight tile over eight tokens for 512 MACs per cycle.
- `tb/batch_linear_tb.cpp`, `build_batch_linear.tcl`, and
  `output/batch_linear_4x16x8.zip`: tests, build, and packaged IP.

### Full token decoder

- `src/qwen2g_layout.h`: generated compile-time offsets and Qwen dimensions.
  It is generated by `09_large_model/model_layout.py`; it should not be edited
  manually.
- `src/qwen2g_decode.h/.cpp`: the fixed-point implementation and both HLS tops.
  `qwen2g_decode_token` is the single-token test boundary. `qwen2g_generate`
  is the real persistent top: it accepts a prompt, processes it in layer-major
  blocks of up to eight tokens, generates tokens without returning to the host
  between layers, and writes result token IDs.
- One layer performs RMSNorm, QKV, Qwen split-half RoPE, KV append,
  12-query/2-KV-head GQA, Attention output projection, residual, second
  RMSNorm, fused Gate/Up, SwiGLU, Down projection, and residual. After layer 28
  it performs final RMSNorm and streams the tied embedding through LM-head
  argmax without storing 151,936 logits.
- The batch linear core broadcasts one 512-bit 4x16 weight tile to eight token
  lanes, preserving 512 INT8 MACs per cycle. RMSNorm, residual, SwiGLU, and
  Attention use four physical token lanes in two sequential groups, reducing
  duplicated arithmetic while retaining weight-reuse parallelism.
- `run_qwen2g_csim.tcl` checks linear and batch-linear bit exactness, RoPE,
  KV/GQA, batch Attention, and bounded RMSNorm/SwiGLU error.
- `run_qwen2g_generate_csim.tcl` checks the persistent prompt/generation
  controller and memory-side command behavior.
- `build_qwen2g_decode.tcl` and `output/qwen2g_decode_token.zip` retain the
  single-token debug IP; `build_qwen2g_generate.tcl` and
  `output/qwen2g_generate.zip` produce the current integration IP.
- `qwen2g_*_prj/`: generated HLS projects, schedules, RTL, and reports.
- `ARCHITECTURE.md`: intended final persistent-command architecture and
  numerical contract.
- `README.md`: build and weight-tile format.

Latest HLS estimate for `qwen2g_generate`: 7.015 ns against a 7.5 ns target
(`142.55 MHz` estimated), 740 BRAM18K, 1,099 DSP48, 101,386 FF, and 198,854
LUT. The main batch-linear block keeps 785 DSPs and 65,426 LUTs. These are HLS
estimates, not post-route proof; the isolated Vivado build supplies the real
whole-system utilization and timing gate. The packaged ZIP SHA-256 is
`702e32f8cb58bacad513f264c2bdff953d484e000acc61a95dae74756de4e569`.

## 11. `09_large_model`: Qwen training, layout, and export

- `target.json`: single source of truth for model shape, quantization, 2 GiB
  region map, context limits, and LoRA settings.
- `capacity_plan.py` and `capacity_report.json`: analytical proof that weights,
  scales, biases, norms, descriptors, and KV cache fit in 2 GiB.
- `model_layout.py`: allocates every tensor at deterministic aligned addresses
  and generates both host JSON and the HLS C++ header.
- `model_layout.json`: full host-side DDR contract.
- `test_model_layout.py`: checks non-overlap, alignment, dimensions, region
  limits, and header/JSON agreement.
- `prepare_env.ps1`: creates the CUDA Python environment on the E drive.
- `download_model.ps1`: resumes and hash-checks the Qwen base model.
- `download_dataset.ps1`: downloads and verifies the pinned SmolTalk Parquet
  files.
- `train_lora.py`: applies rank-16 LoRA to Q/K/V/O and Gate/Up/Down projections,
  uses BF16, gradient checkpointing, batch one, and gradient accumulation.
- `finalize_training_report.py`: converts trainer/checkpoint state into a
  compact, hashed completion record.
- `validate_dialogue.py`: merges the adapter with the base model and checks
  representative Chinese, encouragement, and arithmetic replies.
- `export_quantized.py`: merges the adapter, performs symmetric per-row INT8
  quantization, packs matrices as 4x16 tiles, writes Q0.24 scales, Q6.10 bias,
  Q2.14 norms, RoPE metadata, hashes, and the final sparse DDR image.
- `verify_quantized.py`: parses every exported tensor and checks the complete
  image, 19-bit Q0.24 scale contract, sampled dequantization error, and hashes.
- `test_quant_pack.py`, `test_metadata.py`, and `test_model_layout.py`: verify
  tile ordering, metadata records, dimensions, non-overlap, and generated
  C++/JSON agreement.
- `requirements.txt`: exact Python package requirements.
- `__pycache__/`: generated bytecode.

Large external assets are intentionally under `E:\accelerator\qwen2g`: the
virtual environment, Hugging Face cache, 3.09 GB base model, verified dataset,
training checkpoints, final adapter, and approximately 1.55 GB quantized
`model.bin`. The full LoRA run completed 142/142 steps: loss moved from
2.1082 to 0.6583 and evaluation loss is 0.60660356. The adapter SHA-256 is
`e5477124b6e860c1c3006dfcc78374f5b8a4ecccbff84b8914a6ccc4310bf382`;
the quantized model SHA-256 is
`ade906fe0d2430037ae24482ba00a589873580d5ffbb4d173ff55e1a546f3440`.

## 12. DDR layout of the current model

The current design uses only working channel C0, `0x00000000-0x7fffffff`:

| Region | Address | Purpose |
| --- | --- | --- |
| Metadata | `0x00000000-0x00ffffff` | boot/header/descriptor data |
| Model | `0x01000000-0x60ffffff` | packed INT8 weights and parameters |
| K cache | starts `0x61000000` | 28-layer GQA K cache |
| V cache | starts `0x64800000` | 28-layer GQA V cache |
| Activations | starts `0x69000000` | ping-pong/intermediate buffers |
| Scratch | starts `0x6d000000` | temporary workspace |
| Commands/results | starts `0x79000000` | host/engine control queues |
| Staging | starts `0x7a000000` | load and transfer workspace |

The exported `model.bin` is 1,547,047,424 bytes. The capacity model counts
weights, four-byte per-row scales, and alignment for a packed-model total of
1,549,045,760 bytes, leaving 61,566,976 bytes in the model region. K and V
together use 117,440,512 bytes for a 4096-token context. All 113 matrix records
pass verification; maximum sampled dequantization error is 0.001560211.

## 13. What is complete and what is not

Complete and hardware accepted:

- PCIe Gen2 x4 XDMA endpoint and Windows driver path.
- C0 2 GiB DDR access, landmark tests, 64 MiB verification, and bandwidth.
- Tiny-model INT8 GEMV and complete hybrid inference.
- Recovery bitstream with positive routed timing.

Complete at HLS/software level but not yet hardware accepted:

- Fixed-point Transformer operator prototypes.
- 64-MAC decode and 512-MAC prefill linear engines.
- Persistent 28-layer Qwen generator with 8-token prefill and shared decode.
- Qwen 2 GiB capacity and deterministic memory-layout generation.
- Full 142-step LoRA training, merged-model dialogue validation, INT8 export,
  and complete quantized-image verification.
- Qwen BD integration, five C0-only AXI address spaces, clock/reset topology,
  and AXI-Lite control/status mapping.

Still required for the requested final system:

- Finish the isolated whole-system Vivado run, close post-route timing, and
  generate a new bitstream without touching the accepted recovery image.
- Let the user program that bitstream manually, then validate token generation
  and dialogue on the physical card.
- Clone the preset `board.prj`, enable MIG native debug in a separate C1-only
  diagnostic build, and capture the failed calibration stage. Current evidence
  already shows C0 calibration succeeds, C1 calibration does not, and the
  vendor reference design fails the same first C1 write.

## 14. Generated files versus source files

Normally edit only `src/`, `tb/`, `.py`, `.ps1`, `.tcl`, `.xdc`, `.json`, and
the explanatory Markdown files. Treat `*_prj/`, `.Xil/`, `__pycache__/`,
`*.jou`, `*.log`, `output/*.zip`, and Vivado run directories as generated
evidence. Delete/rebuild generated directories only when a clean rebuild is
intended; never delete or overwrite the accepted recovery bitstream.

## 15. `10_full_runtime`: thin host boundary for the persistent engine

- `qwen_fpga.c`: native XDMA loader and command tool. It loads the two verified
  image segments, writes prompt token IDs, programs the exact HLS register map,
  waits for `ap_done`, checks status/generated count, and reads result token
  IDs. It does not implement model math.
- `chat.py`: Qwen chat-template/tokenizer wrapper, fixed image-hash validation,
  one-turn queries, and an interactive history loop.
- `build.bat` and `xdma_public.h`: x64 MSVC build and driver GUID contract.
- `README.md`: addresses, build command, and manual-programming runtime order.

This directory is intentionally last in the flow: `09_large_model` creates the
DDR image, `08_full_fpga` consumes it, `03_vivado` connects the engine to XDMA
and C0, and `10_full_runtime` submits only whole prompts/generation requests.
