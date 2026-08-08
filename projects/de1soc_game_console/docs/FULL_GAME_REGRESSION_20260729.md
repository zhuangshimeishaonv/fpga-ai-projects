# Full game-console regression — 2026-07-29

## Target

- Board: Terasic DE1-SoC
- FPGA: Cyclone V `5CSEMA5F31C6`
- Quartus/cable host: Quartus Prime Standard 25.1
- HPS: Cortex-A9 bare metal, MMU and caches enabled in game runtimes
- Display: 640x480 RGB565 through the resident FPGA GPU

## Fixed defects

1. The fast launcher accepted `-SkipWad` without proving that the WAD at
   `0x10000000` was still intact. A preceding memory diagnostic had replaced
   its header with `0x01234567/0x89abcdef/0x55aa33cc`. The launcher now starts
   the safe network loader, validates the WAD header, and falls back to a full
   transfer on failure.
2. Legacy exit scripts used a fixed millisecond hold for a recovery gesture
   that is counted in rendered frames. This failed in Star Racer at a lower
   frame rate. The unified regression uses the immediate ESC contract.
3. Doom and VoxelCraft lacked the common JTAG input-injection path, preventing
   end-to-end automated play tests. Both now accept the same reserved,
   disabled-by-default diagnostic input block as the resident games.
4. The old fragmented tests depended on obsolete slot-number assumptions.
   `scripts/jtag_test_all_games.cfg` is now the single current 10-game test.

## Coverage

The final physical-board run exercised:

| Area | Actions |
|---|---|
| Main menu | initial render, selection navigation, game launch |
| Dashboard | open and close |
| Settings | enter/leave, theme, motion and scanline toggles |
| Doom FreeDoom | enter, menu confirmation, movement, turning, fire, ESC |
| Neon Snake | turn, boost, ESC |
| Brick Blaster | paddle left/right, ESC |
| Star Racer | lane change, boost, ESC |
| VoxelCraft | move, turn, jump, break, place, ESC |
| Fighter 97 | approach, light/heavy/chord attacks, ESC |
| Turbo Kart | steer, accelerate, drift, ESC |
| Ultraman Arena | approach, light/heavy/chord attacks, ESC |
| Mushroom Quest | run, jump, ESC |
| Nova Grand Prix | accelerate, steer, drift, ESC |

Every game had to satisfy all of these gates:

- expected runtime mailbox magic;
- UI/runtime frame counter increased after interaction;
- FPGA GPU frame counter increased after interaction;
- GPU fault register remained zero;
- ESC returned to the `GCS1` menu runtime.

Final hardware result:

```text
ALL_GAMES_REGRESSION_PASS games=10 menu=pass play=pass exit=pass gpu_faults=0
```

USB idle-state verification after deployment detected two keyboard interfaces,
one mouse interface and the DE1-SoC USB2512B hub. A 30-second sample completed
with HID status `READY` and zero transfer errors.

## Reproduction

On the cable host:

```powershell
& 'C:\FPGA\intelFPGA_lite\25.1\quartus\bin64\openocd.exe' `
  -f 'C:\Users\viva\de1soc_vgx5_geometry_games_v2\jtag_test_all_games.cfg'
```
