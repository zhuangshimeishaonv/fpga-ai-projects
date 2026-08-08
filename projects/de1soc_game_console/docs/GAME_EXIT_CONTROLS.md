# Unified game exit controls

Every game in the bare-metal console has the same recovery path:

- hold keyboard `Escape` for about 1.2 seconds; or
- hold all four DE1-SoC `KEY` pushbuttons together.

The gesture returns to the resident console at `0x06000000`; it does not reset
the FPGA, reload the SOF, or discard the other resident game images in DDR.
Mouse buttons are deliberately not used for system exit because some wireless
receivers emit ambiguous or stale mouse reports.

## Covered games

- Doom / FreeDoom
- Neon Snake
- Brick Blaster
- Star Racer
- VoxelCraft

## Regression

Build-time tests:

```powershell
wsl.exe bash -lc "cd /mnt/e/FPGA_Projects/de1soc_game_console && bash scripts/build_game_console.sh && bash scripts/build_stage1.sh"
```

Board-level JTAG regression, after the verified SOF and resident images are
running:

```powershell
C:\FPGA\intelFPGA_lite\25.1\quartus\bin64\openocd.exe `
  -f scripts\jtag_test_other_game_exits.cfg
```

The required final marker is:

```text
OTHER_GAME_EXIT_REGRESSION_PASS games=4
```
