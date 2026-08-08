# DE1-SoC command-driven INT8 NPU

This is a standalone project for the photographed pre-Rev.F Terasic DE1-SoC
(`5CSEMA5F31C6`). It does not modify the oscilloscope or game-console project.

## What is implemented

- HPS Cortex-A9 command/control through the lightweight HPS-to-FPGA bridge.
- FPGA-resident 8-lane signed INT8 MAC datapath using eight DSP blocks.
- 64-byte activation buffer and 64-byte weight buffer.
- Signed 32-bit bias and accumulator.
- `DOT_INT8` and `DOT_INT8_RELU` commands.
- Busy/done/error, cycle counter and completed-job counter.
- Self-checking RTL simulation and an independent ARM software reference test.

This is the verified compute/control foundation of an NPU. It is not yet a
complete YOLO accelerator: convolution tiling, DMA, larger on-chip buffers,
quantization scales and layer scheduling are future stages.

## Build

Requirements:

- Quartus Prime Lite 25.1 at `E:\intelFPGA_lite\25.1\quartus`
- WSL with `iverilog` and `arm-none-eabi-gcc`

Commands:

```powershell
.\scripts\run_rtl_test.ps1
.\scripts\build_arm_selftest.ps1
.\scripts\compile_npu.ps1
```

Expected main outputs:

- `hardware/quartus/output_files/npu.sof`
- `software/selftest/build/npu-selftest.elf`
- `artifacts/rtl_selftest.log`

## Hardware test

The safe flow is:

1. Copy `npu.sof`, `npu-selftest.elf`, and the four deployment scripts to
   `C:\Users\viva\de1soc_npu` on the USB-Blaster host.
2. Run `halt_and_verify_hps.ps1`; it validates both JTAG IDs and proves CPU0 is
   halted.
3. Run `program_npu_and_test.ps1` with the expected SOF and ELF SHA-256 values.
4. The script consumes the halt evidence, programs only volatile FPGA SRAM,
   performs an official BootROM warm-reset/halt, loads the ARM test into OCRAM,
   and requires `NPU_HARDWARE_SELFTEST_PASS`.

No flash or SD-card write is performed. Reprogramming the NPU temporarily
replaces the oscilloscope FPGA image until the scope SOF is restored.

See [hardware-test-report.md](docs/hardware-test-report.md) and
[register-map.md](docs/register-map.md).
