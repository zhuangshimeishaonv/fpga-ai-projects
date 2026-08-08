# Hardware test report — 2026-07-30

## Target and toolchain

- Board: photographed pre-Rev.F DE1-SoC
- FPGA: Cyclone V SoC `5CSEMA5F31C6`
- Quartus: Prime Lite 25.1std.0 Build 1129
- JTAG chain: HPS `0x4BA00477`, FPGA `0x02D120DD`
- FPGA clock: HPS `h2f_user0_clk`, 100 MHz

## Verification results

- Icarus Verilog self-check: `NPU_RTL_SELFTEST_PASS`
- Full synthesis, fit and TimeQuest: pass
- Fully constrained for setup and hold: yes
- Whole-design worst setup slack: +2.110 ns
- NPU clock-domain setup slack: +6.128 ns
- Whole-design worst hold slack: +0.077 ns
- Resource use: 1,304 ALMs (4%), 1,935 registers, 8/87 DSPs (9%)

## Physical ARM-to-NPU test

The SOF was programmed through USB-Blaster into volatile configuration SRAM.
The ARM program was loaded to HPS OCRAM at `0xFFFF0000`.

Observed output:

```text
NPU_PREFLIGHT id=0x4E505531 caps=0x00080040
NPU_MAILBOX magic=0x4E505550 stage=4 id=0x4E505531 caps=0x00080040
NPU_JOB1 raw=113 expected=113 cycles=40
NPU_JOB2 raw=-10234 relu=0 cycles=10 jobs=2 status=0x00000002
NPU_REGS id=0x4E505531 status=0x00000002 output=0 cycles=10 jobs=2
NPU_HARDWARE_SELFTEST_PASS
```

This proves all of the following on physical hardware:

- the Cortex-A9 can address and identify the FPGA NPU;
- ARM writes reach the NPU operand, weight, bias and command registers;
- eight DSP MAC lanes execute signed INT8 arithmetic;
- the result agrees with an independently calculated ARM reference;
- variable, non-multiple-of-eight vector lengths work;
- ReLU, cycle accounting, status and job accounting work.

## Artifact hashes

- `npu.sof`: `3D3BC628F521E2ED314816280A97B5B08C29270878B4A1CE1E1B76E8CD6FE4FF`
- `npu-selftest.elf`: `C81FA427F1E0F51FE56F9F8769CC87B17FC36A33AC3E422BE881B3407B3AFEC1`
- `npu-selftest.bin`: `6392674ECAB0B3DD97E4EB34FD7E970DF43599B07F91B3E0C482A188E4E08F8E`

## Scope boundary

This validates a command-driven NPU compute primitive, not YOLO inference.
The next engineering stage is a tiled convolution engine with DMA and
double-buffered on-chip SRAM, followed by an ARM layer scheduler.
