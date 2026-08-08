# Doom software optimization — 2026-07-28

## Scope

This revision changes only the Cortex-A9 bare-metal Doom software.  The
verified SOF, PL GPU, VGA timing and HPS/DDR hardware configuration are
unchanged.

## Result

- Native VGA scanout remains 640x480 RGB565.
- Doom's original internal renderer remains 320x200 indexed color.
- Output now fills the complete 640x480 frame with a sharp 2x horizontal and
  exact 5:12 vertical nearest-neighbour mapping.
- Measured gameplay/demo throughput improved from 8.5 FPS to 16.0–16.6 FPS
  across repeated five-second JTAG tests, approximately an 88–95% increase.
- GPU fault word and scanout underrun count remain zero.

This is a higher-quality full-resolution presentation of the original Doom
render, not extra 3D scene samples.  A true 640-wide software renderer would
require replacing the vanilla 320x200 renderer and would reduce performance
substantially on one Cortex-A9 core.

## Implemented changes

1. Replaced per-pixel RGB interpolation with a sharp 3/2/3/2/2 line
   distribution that preserves Doom's intended 4:3 aspect ratio.
2. Converts each indexed pixel once and writes all repeated target rows
   directly, avoiding read-back row copies.
3. Uses cacheable double framebuffers and explicit Cortex-A9/PL310 clean and
   invalidate operations before PL scanout.
4. Maps sequentially overwritten framebuffers as write-back without write
   allocation.
5. Enables Cortex-A9 dynamic branch prediction when Doom installs its MMU
   table.
6. Enables Cortex-A9-tuned LTO and interprocedural optimization.
7. Unrolls the hot wall-column and floor/ceiling-span renderer loops four
   pixels at a time.
8. Makes the Doom renderer use the DoomGeneric 320x200 indexed buffer
   directly, removing an unnecessary 64 KiB copy per frame.
9. Adds host scaler bounds/content tests, a reliable Doom launch helper,
   board-side profiling, and statistical PC sampling.

## Verification

```text
DOOM_EXIT_POLICY_SELFTEST_PASS
DOOM_FRAME_SCALER_SELFTEST_PASS source=320x200 output=640x480
DOOM_SOFTWARE_PROFILE frames=17->100 delta=83 fps_x10=166
DOOM_SOFTWARE_GPU fault=0x00000000 underruns=0
DOOM_RETURN_RESULT magic=47435331 status=0
DOOM_LAUNCH_RETRY_PASS
```

The captured real framebuffer is:

- `reports/doom_optimized_frame.rgb565`
- `reports/doom_optimized_frame.png`

## Build and run

```powershell
wsl.exe bash -lc "cd /mnt/e/FPGA_Projects/de1soc_game_console && bash scripts/build_doom_baremetal.sh"
```

Copy `software/doom_baremetal/build/doom_baremetal.bin` to the deployment host
as `doom_console.bin`, then restart the existing network loader with
`start_game_console_remote.ps1 -SkipWad`.  No SOF download is required while
the verified hardware remains programmed.
