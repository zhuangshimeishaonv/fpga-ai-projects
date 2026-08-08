# Hardware test report — 2026-07-30

## Target and toolchain

- Board: photographed pre-Rev.F DE1-SoC
- FPGA: Cyclone V SoC `5CSEMA5F31C6`
- Quartus: Prime Lite 25.1std.0 Build 1129
- JTAG chain: HPS `0x4BA00477`, FPGA `0x02D120DD`
- FPGA clock: HPS `h2f_user0_clk`, 100 MHz

## Verification results

- RTL: `YOLOV5_TENSOR_ENGINE_RTL_PASS macs_per_cycle=261`
- Analysis & Synthesis: pass
- Fitter: pass
- Assembler: pass
- TimeQuest: setup and hold pass at every analyzed corner
- Slow 1100 mV, 85 °C setup slack: `+0.332 ns`, TNS `0`
- Slow 1100 mV, 85 °C hold slack: `+0.216 ns`, TNS `0`

Fitter resources:

- ALMs: 7,629 / 32,070 (24%)
- registers: 10,375
- block-memory bits: 552,960 / 4,065,280 (14%)
- RAM blocks: 90 / 397 (23%)
- DSP blocks: 87 / 87 (100%)

The physical compute peak at the constrained 100 MHz clock is 26.1 GMAC/s or
52.2 GOPS when multiply and add count separately.

## Physical ARM-to-NPU test

The SOF was loaded through USB-Blaster into volatile configuration SRAM. Before
programming, CPU0 was proven halted. The ARM test was then loaded into HPS OCRAM
at `0xFFFF0000`.

Observed evidence:

```text
NPU_PREFLIGHT id=0x4E505532 caps=0x091D5700 peak_mac=261
NPU_MAILBOX magic=0x4E505550 stage=4 id=0x4E505532 caps=0x091D5700 peak_mac=261
NPU_JOB cycles=5 macs=4437 jobs=2 status=0x00000002
NPU_RESULTS first=365/365 last=-505/-505 checksum=0x5B03D9B6/0x5B03D9B6 relu_zeros=29
NPU_REGS id=0x4E505532 caps=0x091D5700 peak=261 status=0x00000002 k=1 cycles=5 jobs=2 macs=261
NPU_HARDWARE_SELFTEST_PASS
```

The first job used 17 K-groups and therefore issued
`17 × 261 = 4,437` MACs. All 29 signed results matched an independent ARM
reference. The second job proved ReLU on every output channel.

## Artifact hashes

- `yolov5_npu.sof`:
  `53A3BE9DF950B45AED3119CC1185C48925AE98154A0FE86ADF0588BD3D67C474`
- `npu-selftest.elf`:
  `47EBA385480F0D9A3271691FA441A27E6CA46BB1A3456D2DCAC0090A03B85DAF`
- `npu-selftest.bin`:
  `D001E3D6FBFA7F99A09D91629381406B14A4622E0F5FBFBA700380C3DD544993`

## Scope boundary

This proves a high-throughput YOLOv5-oriented tensor tile on physical hardware.
It does not yet prove end-to-end YOLOv5 inference. The next required subsystem
is HPS-DDR DMA with double buffering, followed by the 3×3 window generator,
requantization/SiLU, ARM layer scheduler, and model conversion.
