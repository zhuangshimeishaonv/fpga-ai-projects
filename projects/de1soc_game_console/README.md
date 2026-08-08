# DE1-SoC bare-metal game console and voxel GPU

Cross-project architecture, artifact identity and maintenance rules are indexed
at `E:\FPGA_Projects\FPGA_AI_PROJECTS_INDEX\README.md` (2026-07-31). This
project remains the canonical reusable-GPU source tree.

This E-drive development tree contains a validated no-Linux game-console
runtime built on the DE1-SoC HPS + PL GPU. It has a 640×480 resident game
selector, a bare-metal FreeDoom port and a ten-game board regression.

Start with [`GPU_REUSE_AI_HANDOFF.md`](GPU_REUSE_AI_HANDOFF.md). It is the
current source of truth for the GPU architecture, ABI, memory map, build,
simulation, deployment and reuse procedure. The current save record is
[`docs/PROJECT_SAVE_RECORD_20260730.md`](docs/PROJECT_SAVE_RECORD_20260730.md).

This is a clean-room HPS + PL project for the Terasic DE1-SoC
(`5CSEMA5F31C6`) using Quartus Prime Lite 25.1.

The recoverable handoff checkpoint is:

```text
checkpoints\20260730_gpu_reuse_handoff_v1
checkpoints\20260730_gpu_reuse_handoff_v1.zip
```

`AI_HANDOFF_MANUAL.md`, the TF-card experiments and the old Linux/DoomGPU
material are historical only and must not override the current handoff.

It does not import any previously generated HPS system, handoff, SPL,
preloader, U-Boot, Linux kernel, device tree, or TF-card image. Previous
artifacts are treated only as failure records.

## Bring-up gates

1. Generate a new HPS-only Platform Designer system from documented board and
   DDR3 parameters.
2. Build a new SOF and a new handoff from that system.
3. Run a small OCRAM-resident initialization/test program through JTAG.
4. Prove DDR calibration and memory tests before enabling any FPGA-to-SDRAM
   GPU traffic.
5. Add the command DMA front end and raster core only after gate 4 passes.

## Generate the fresh HPS system

```powershell
Set-Location 'C:\Users\minga\Desktop\vps\de1soc_baremetal_voxel_gpu'
& 'E:\intelFPGA_lite\25.1\quartus\sopc_builder\bin\qsys-script.exe' `
  --script='C:\Users\minga\Desktop\vps\de1soc_baremetal_voxel_gpu\scripts\create_hps_ddr_system.tcl'
```

Expected output:

`hardware/hps_ddr/hps_ddr.qsys`

The next step is to generate HDL from this system, connect only its HPS DDR3
memory conduit in a minimal top level, apply the Quartus-provided DE1-SoC
baseline pin constraints, and compile the HPS-only SOF.

## Current gate

The fresh HPS-only SOF and OCRAM-resident DDR stage0 are built and uploaded to
the remote JTAG host.  The stage0 does not continue into U-Boot or Linux.  It
initializes the 800 MHz Cortex-A9 clock, dedicated HPS IO and DDR3 using the
fresh handoff, then tests data lines, address aliases, samples spanning 1 GiB,
and windows at both ends of memory.

This gate passed on the physical board on 2026-07-26: DDR calibrated and all
34,551 checks spanning the 1 GiB address space completed successfully.  See
`docs/DDR_STAGE0_STATUS.md` for exact artifacts, hashes, and mailbox values.

The next hardware gate passed as well. Bare-metal ARM accesses the GPU CSR
through LWH2F, and the FPGA writes HPS DDR through its 128-bit F2SDRAM master.
Four hardware DMA beats, the completion counter and all 512 data bits were
independently checked over JTAG. Linux, U-Boot runtime, TF storage and legacy
project artifacts are not involved.

The programmable raster/display gate is complete. PL fetches a command ring
from HPS DDR and rasterizes RGB565 triangles with a 16-bit Z buffer into a
320 x 240 on-chip render tile. Four tile passes are flushed into a native
640 x 480 RGB565 DDR back buffer. A separate DDR scanout master reads the
front buffer and drives the DE1-SoC VGA DAC at 640 x 480; there is no 2x pixel
duplication. The front buffer changes only at vertical blank.

The DDR-resident Stage1 at `0x01000000` is now a playable bare-metal
Minecraft-Classic-style runtime. Cortex-A9 performs fixed-point camera/world
transforms, collision, gravity, jumping, voxel ray casting, block
break/placement, hotbar selection, visibility rejection and procedural
material subdivision. It renders a 32 x 16 x 32 world with terrain, water,
trees, a detailed house landmark, clouds, distance fog, a crosshair, hearts
and a nine-slot hotbar. The 640 x 480 first-person camera uses an approximately
74-degree vertical and 90-degree horizontal field of view. It spawns on an
open path facing the house rather than on top of nearby terrain. PS/2 W/A/S/D
and arrow keys control movement and view; Space jumps, Shift sneaks, E breaks
and Q places.

Changing gameplay or scene generation changes only Stage1 and DDR commands;
it does not require FPGA recompilation. No Linux, TF card or nonvolatile
storage is used. Host preview exports the exact four-tile command stream and
reconstructs the final 640 x 480 frame before board deployment.

## High-detail still-life program

`software/still_life/still_life.c` is a separate static 3D demonstration that
does not replace the game Stage1. It generates a 640 x 480 studio still life
from 9,310 shaded surface triangles: four finely tessellated spheres, a
projected box, a faceted stone column, an arch, contact shadows, and graded
wall/floor lighting. It submits 9,753 tile-visible triangle commands and four
DDR FLUSH commands, presents framebuffer 1 at `0x20100000`, then leaves the
Cortex-A9 in WFI while PL scanout continues.

Build it under WSL:

```powershell
bash -lc "/mnt/c/Users/minga/Desktop/vps/de1soc_baremetal_voxel_gpu/scripts/build_still_life.sh"
```

Expected binary:

`software/still_life/build/still_life.bin`

Verified binary SHA-256:

`C31A5144BC8AC3DE1A1B7793AB81D4B9C03822E647422F75E271101851BDB8CD`

With the matching SOF already running, upload that binary and
`scripts/jtag_load_still_life.cfg` to
`C:\Users\viva\de1soc_gpu_gate`, then run:

```powershell
& 'C:\FPGA\intelFPGA_lite\25.1\quartus\bin64\openocd.exe' `
  -f 'C:\Users\viva\de1soc_gpu_gate\jtag_load_still_life.cfg'
```

The physical-board gate passed on 2026-07-26 with `head == tail`,
`fault == 0`, `underrun == 0`, and 9,310 source triangles. A full 614,400-byte
JTAG readback of framebuffer 1 was converted to PNG and compared against the
signed-16.16 host reference model. All 307,200 pixels matched exactly; both
PNGs have SHA-256
`5007B3F393569A3A113B744F4F4F8E597781F1CA9AEF982E72A54950090DA80A`.

## Bare-metal Ethernet loading

The project now owns the complete HPS EMAC1 path and a freestanding UDP
loader. JTAG is used only to start the 3.2 KiB loader after Stage0; WADs,
program binaries and other assets are then written to DDR through the
DE1-SoC Gigabit Ethernet port. Per-block ACK/retry and CRC32 protect the
transfer, and a validated program can be executed immediately.

The physical board successfully received the complete 28,795,076-byte
FreeDoom WAD and the 474,844-byte Doom executable through Ethernet, then ran
Doom with advancing software and PL frame counters and zero fault status.
See `docs/ETHERNET_BRINGUP.md` for addresses, commands and verification
evidence.
