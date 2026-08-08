# DE1-SoC high-throughput YOLOv5 tensor engine

Cross-project architecture, artifact identity and maintenance rules are indexed
at `E:\FPGA_Projects\FPGA_AI_PROJECTS_INDEX\README.md` (2026-07-31). This
project is the canonical high-throughput standalone NPU; it is distinct from
the lower-throughput end-to-end VGA integration.

Standalone project for the photographed pre-Rev.F Terasic DE1-SoC
(`5CSEMA5F31C6`). The oscilloscope and game-console projects are not modified.

## Implemented and verified

- Cortex-A9 command/control over the lightweight HPS-to-FPGA bridge.
- 29 output channels and 9 input lanes in parallel.
- 261 signed INT8 MACs per fabric cycle.
- 87 dual-multiply DSP datapaths plus 87 pipelined ALM multipliers.
- 87 independently readable weight banks and a nine-lane activation tile.
- Signed 32-bit bias/accumulation and optional ReLU.
- 100 MHz timing closure at the slow 1100 mV, 85 °C corner.
- Self-checking RTL simulation and physical ARM-to-FPGA JTAG test.

At 100 MHz the compute-array peak is 26.1 GMAC/s, or 52.2 GOPS when a
multiplication and addition are counted separately.

This revision is a physically verified convolution/GEMM compute tile, not a
complete YOLOv5 runtime. HPS-DDR DMA, double buffering, a streaming 3×3 window
generator, quantization/requantization, and the ARM layer scheduler remain to
be integrated before running a full model.

## Rebuild

Requirements:

- Quartus Prime Lite 25.1 at `E:\intelFPGA_lite\25.1\quartus`
- WSL with `iverilog` and `arm-none-eabi-gcc`

```powershell
.\scripts\run_tensor_rtl_test.ps1
.\scripts\build_arm_selftest.ps1
.\scripts\regen_yolov5_system.ps1
.\scripts\compile_yolov5_npu.ps1
```

Main outputs:

- `hardware\quartus\output_files\yolov5_npu.sof`
- `software\selftest\build\npu-selftest.elf`
- `artifacts\tensor_rtl_selftest.log`

The active Quartus revision is `yolov5_npu` and it imports
`hardware\yolov5_system\generated\synthesis\yolov5_system.qip`. Files named
`npu.qsf`, `npu_int8`, or `npu_system` are retained only as the earlier
low-throughput reference and are not inputs to the `yolov5_npu` build.

## Safe hardware test

Deployment uses `C:\Users\viva\de1soc_yolov5_npu` on the USB-Blaster host.
Run `halt_and_verify_hps.ps1` first, then `program_npu_and_test.ps1` with the
documented SOF and ELF SHA-256 values. The flow verifies both JTAG IDs, consumes
fresh CPU-halt evidence, programs volatile FPGA SRAM only, loads the ARM test
into OCRAM, and requires `NPU_HARDWARE_SELFTEST_PASS`.

No SD card or configuration flash is written. Power cycling removes this FPGA
image.

See [architecture.md](docs/architecture.md),
[register-map.md](docs/register-map.md), and
[hardware-test-report.md](docs/hardware-test-report.md).
