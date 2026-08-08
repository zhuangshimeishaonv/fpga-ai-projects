# Other-game exit regression — 2026-07-28

## Scope

Target: Terasic DE1-SoC, Cyclone V SoC  
Cable host: Windows, Quartus Prime Standard 25.1 build 1129  
Execution: resident Cortex-A9 bare-metal images over JTAG/UDP; existing verified
SOF left unchanged

## Software gates

```text
GAME_CONSOLE_MENU_PREVIEW_PASS selected=0 dashboard=-1
GAME_CONSOLE_BUILTIN_SELFTEST_PASS snake=48 breakout=48 racer=48 exit_hold=72 frames=357
STAGE1_CONTROL_SELFTEST_PASS buttons=4 chords=7 fov_h_deg=90
```

## Board gates

The JTAG regression entered each game, held the diagnostic equivalent of the
recovery input, and required the resident menu mailbox `GCS1` afterward:

```text
SNAKE_RUN   magic=0x534E4B31
SNAKE_EXIT  magic=0x47435331
BRICKS_RUN  magic=0x42524B31
BRICKS_EXIT magic=0x47435331
RACER_RUN   magic=0x52414331
RACER_EXIT  magic=0x47435331
VOXEL_RUN   magic=0x56585431
VOXEL_EXIT  magic=0x47435331
OTHER_GAME_EXIT_REGRESSION_PASS games=4
```

The CPU remained in the expected resident image ranges with the MMU, I-cache,
and D-cache enabled. The test ended in the console.

## Deployed artifacts

```text
967a473f741b007f0a876cd7533d3f2b512f0cb1215d429bb272a936d03bca62  game_console.bin
534de160ed6ca31216739d5cda2e72809ff60bfab53d623f47cecc2fd9a75466  voxelcraft.bin
```

Local and remote SHA-256 values matched.
