# DE1-SoC Doom SoC

This repository builds a custom Cyclone V SoC design in which the hard
dual-core Cortex-A9 runs Linux and Doom while a purpose-built FPGA Doom GPU
executes 2D render commands and drives the DE1-SoC VGA DAC.

## Frozen target

- Board: Terasic DE1-SoC Rev.H (`H0` PCB), FPGA `5CSEMA5F31C6`
- Reference hardware: Terasic Rev.H GHRD / Quartus 20.1.1 handoff
- Maintained build target: Quartus Prime Lite 25.1, Build 1129
- CPU memory: 1 GiB HPS DDR3
- System disk: 16 GB TF card in the HPS SD/MMC socket
- Input: HPS USB host with an evdev keyboard/mouse receiver
- Display: FPGA-side 24-bit VGA DAC, 640x480 at approximately 60 Hz
- Game surface: 320x200, 8-bit indexed color, scaled 2x and vertically centered

The existing board Linux image and unrelated Quartus projects are inputs and
evidence only. This project is isolated so regenerating Platform Designer IP
cannot overwrite those files.

## Intended data path

```text
TF -> SPL/U-Boot -> Linux -> Doom on Cortex-A9
                              |
                              | command ring, textures, framebuffers in DDR3
                              v
                     FPGA-to-HPS SDRAM ports
                              |
                     custom Doom 2D GPU
                              |
                  indexed framebuffer + palette
                              |
                         VGA 640x480
```

The GPU is not merely a framebuffer. Its final command set includes Doom
column/span texture operations, translated/fuzz columns, fill/copy, fences,
and vblank-synchronized swap. See `docs/ARCHITECTURE.md` for the hardware and
software contracts.

## Repository layout

```text
docs/        architecture, address map, verification gates
include/     shared C ABI
rtl/         synthesizable SystemVerilog
sim/         self-checking RTL tests
model/       bit-accurate software reference model
ip/          Platform Designer component metadata
quartus/     project and generated-system source descriptions
software/    Linux driver, userspace library, Doom backend, rootfs overlay
scripts/     reproducible build/test/program/deploy entry points
output/      release artifacts and manifests (generated)
```

## Current milestone

The current RTL milestone implements and tests the command ABI, FIFO/packet
assembly, the first raster primitives, the Avalon-MM CSR plane, defensive DMA
address checking, and indexed VGA scanout. The DDR master, Platform Designer
integration, Linux driver, and Doom port are subsequent gated milestones; they
are not considered complete merely because the RTL unit tests pass.

The compile-only RTL gate can be run with:

```powershell
powershell -ExecutionPolicy Bypass -File scripts/build_rtl_smoke.ps1 `
  -QuartusRoot E:\intelFPGA_lite\25.1\quartus
```

It targets the verified Rev.H basic-I/O pins solely to exercise Quartus
analysis, fitting, and STA. Its output is not a Doom SoC image and must not be
programmed onto the board.

Run the self-checking RTL regression with an existing ModelSim Intel FPGA
installation (the value is the directory containing `vlib.exe`, `vlog.exe`,
and `vsim.exe`):

```powershell
powershell -ExecutionPolicy Bypass -File scripts/run_rtl_sim.ps1 `
  -Simulator ModelSim -ModelSimRoot <modelsim-bin-directory>
```

The script uses a versioned Docker fallback only when requested or when no
working native simulator is found, and it requires both a zero exit status and
the `DOOMGPU_MILESTONE1_PASS` marker.

Run every currently implemented RTL block with ModelSim in one warning-clean,
self-checking regression:

```powershell
powershell -ExecutionPolicy Bypass -File scripts/run_rtl_regression.ps1 `
  -ModelSimRoot <modelsim-bin-directory> `
  -BuildDir <temporary-build-directory>
```

Expected final output is `DOOMGPU_RTL_REGRESSION_PASS tests=5`; the fifth test
is an expected-failure elaboration check proving that an invalid DMA alignment
parameter is rejected. The next gate
after this command is the compile-only Quartus smoke build above; neither test
command produces a board-programmable Doom SoC image.
