# Fighter 97 V2

Fighter 97 V2 is an original 640x480 bare-metal 2D arcade fighting game for
the DE1-SoC console. Its visual grammar and match pacing target late-1990s
Neo Geo fighters without embedding an original commercial ROM or extracted
commercial game assets.

## Visual pipeline

- One full-resolution RGB565 sunset street-tournament stage.
- Two original ARGB1555 sprite sheets, eight full-body poses per fighter.
- 32-bit aligned background copy and keyed 16-bit sprite compositing.
- Large fighters, top health/timer HUD, bottom ADV gauges, round stocks,
  combo callouts, impact rings, hit flash and special-projectile effects.
- Source PNGs and the deterministic conversion tool are preserved under
  `art/fighter97_v2/` and `tools/build_fighter97_assets.py`.

The image assets were generated with the built-in image generation tool and
then deterministically cropped, nearest-neighbor scaled, chroma-keyed and
packed for the target. Final assets are rebuilt with:

```powershell
python tools\build_fighter97_assets.py `
  --source-dir art\fighter97_v2\source `
  --out-dir art\fighter97_v2\generated
```

## Gameplay

- State machine: idle, walk, crouch, jump, punch, kick, special, block, hit,
  knockdown and win.
- Active-frame attack windows, range and damage definitions.
- Hurt/attack distance tests, chip damage while blocking and knockback.
- Hit stop, hit flash, combo window and combo counter.
- ADV energy gain and a 50-point two-button special.
- CPU opponent spacing, guard, jump, punch, kick and special decisions.
- 60-second rounds, K.O., round reset and persistent win count.
- Common long-hold return-to-menu path.

## Controls

| Control | Action |
|---|---|
| A / D or arrows | Move / hold away to guard |
| W / Up | Jump |
| S / Down | Crouch |
| F / board A | Punch |
| E / board B | Kick |
| Punch + Kick | Special when ADV is at least 50 |
| Hold all board keys or Escape | Return to console |

## Verification

- `-Wall -Wextra -Werror` ARM and host builds: PASS.
- Deterministic fighter logic test: normal hit, block chip damage, combo and
  special K.O.: PASS.
- Built-in 501-frame multi-game regression: PASS.
- JTAG hardware test:
  - enter marker `0x46393732`: PASS;
  - movement/punch/kick/special input sequence: PASS;
  - console and GPU frame counters advance: PASS;
  - GPU fault remains zero: PASS;
  - long-hold return to menu marker `0x47435331`: PASS.

Final program:

```text
game_console.bin
size: 1,402,432 bytes
sha256: dbd4378ef277e52f0bcee6f3be1965aac3a46229f6629875c3463f4e886952e6
```

