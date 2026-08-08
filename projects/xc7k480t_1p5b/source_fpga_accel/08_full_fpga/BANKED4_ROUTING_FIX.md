# Banked4 routing-oriented HLS architecture

## Why this variant exists

The original prefill linear engine fully unrolled all of these dimensions:

- 8 prompt tokens
- 4 output rows
- 16 reduction lanes

That creates 512 concurrent INT8 products in `batch_linear_q10`. The complete
token partition also exposes eight independent copies of each large activation
buffer. HLS estimated 817 DSPs for this function alone, while the complete
Vivado design reached about 81% DSP utilization and severe global-routing
congestion.

The Banked4 variant retains the 8-token command and memory layout but implements
four token lanes. Each 512-bit packed weight is read once, held for two cycles,
and applied to token groups 0-3 and 4-7. The arithmetic array therefore remains
hardware-parallel:

```text
4 token lanes x 4 row lanes x 16 K lanes = 256 parallel MACs
```

This is temporal folding of one tensor dimension, not scalar execution. It
halves the widest multiplier/fanout structure while retaining weight reuse and
the 16-lane reduction tree.

## Source selection

- Default build: `LINEAR_TOKEN_LANES=4`.
- Legacy reproduction: define `QWEN2G_FULL_TOKEN_LANES` to restore eight linear
  token lanes.
- The existing version 1.1 IP ZIP and all previous DCP/bitstream files remain
  untouched.

## C simulation

Run from this directory:

```powershell
E:\vivado\Vitis_HLS\2022.2\bin\vitis_hls.bat -f run_qwen2g_csim.tcl
```

Expected final markers include:

```text
QWEN2G_BATCH_LINEAR_BITEXACT_PASS
QWEN2G_BATCH_ATTENTION_BITEXACT_PASS
QWEN2G_DECODE_KERNEL_CSIM_PASS
CSim done with 0 errors
```

The Banked4 CSim passed on 2026-07-20.

## HLS synthesis and export

Run:

```powershell
E:\vivado\Vitis_HLS\2022.2\bin\vitis_hls.bat -f build_qwen2g_q14_10_score22_banked4.tcl
```

Expected output:

```text
output\qwen2g_generate_q14_10_score22_banked4.zip
```

The exported VLNV is `local.fpga:llm:qwen2g_generate:1.3`.

Before Vivado integration, compare the new `csynth.rpt` with version 1.1:

- `batch_linear_q10` DSP use should fall substantially from 817.
- Top-level DSP use must leave routing margin while still implementing hundreds
  of parallel multipliers.
- The target clock remains 7.5 ns (133.33 MHz system operation).
- CSim bit-exact markers must remain unchanged.

## Vivado acceptance

Use a new project/output directory for the 1.3 IP. Publish a bitstream only when:

- route status has zero failed nets and zero overlaps;
- setup WNS is non-negative;
- hold WHS is non-negative;
- implementation DRC has no errors.

The user performs FPGA programming and host reboot manually. Build scripts must
not program the device, reboot the remote host, or alter unrelated Vivado jobs.
