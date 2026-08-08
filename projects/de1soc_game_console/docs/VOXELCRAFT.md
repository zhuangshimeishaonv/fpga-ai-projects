# VoxelCraft bare-metal game

VoxelCraft is an original Minecraft-style voxel sandbox for the DE1-SoC.
It does not use Linux, Mojang code, or Mojang assets. Cortex-A9 runs the
world, player controller, collision, procedural textures, culling and command
generation. The VGX2 PL GPU rasterizes the resulting 640 x 480 scene into the
HPS DDR double buffer and drives the board VGA DAC.

## Current world

- 64 x 24 x 64 editable blocks (96 KiB)
- multi-scale deterministic terrain
- beaches, water, plains, hills, snow line, stone, coal and bedrock
- trees and a handcrafted spawn village
- two detailed houses, paths, farm and roofed well
- sixteen block/material IDs
- distance-adaptive procedural block textures
- sky gradient, square clouds, sun and distance fog
- selection outline, crosshair, hearts, experience bar, textured nine-slot
  hotbar and first-person arm

## Four-button controls

Single buttons remain responsive movement controls. Two-button actions are
recognized only when exactly that pair is held, so they do not also move the
player.

| Input | Action |
|---|---|
| KEY0 | walk forward |
| KEY1 | walk backward |
| KEY2 | turn left |
| KEY3 | turn right |
| KEY0 + KEY1 | break selected block |
| KEY2 + KEY3 | place selected block |
| KEY0 + KEY2 | look up |
| KEY1 + KEY3 | look down |
| KEY0 + KEY3 | jump |
| KEY1 + KEY2 | select next hotbar block |
| all four, held | return to console menu |

## Build and preview

From Windows PowerShell:

```powershell
bash -lc "/mnt/e/FPGA_Projects/de1soc_game_console/scripts/build_stage1.sh /mnt/e/FPGA_Projects/de1soc_game_console"
bash -lc "/mnt/e/FPGA_Projects/de1soc_game_console/scripts/preview_direction_pitch_gate.sh /mnt/e/FPGA_Projects/de1soc_game_console /mnt/e/FPGA_Projects/de1soc_game_console/tmp/voxelcraft"
python E:\FPGA_Projects\de1soc_game_console\tools\rasterize_commands.py `
  E:\FPGA_Projects\de1soc_game_console\tmp\voxelcraft\spawn.bin `
  E:\FPGA_Projects\de1soc_game_console\tmp\voxelcraft\spawn.png
```

Expected target artifact:

`software/stage1/build/stage1.bin`, linked at `0x06800000`.

The remote launcher deploys it as `voxelcraft.bin` before starting the menu.
This is a volatile JTAG/UDP runtime; it does not make the board autonomously
bootable.
