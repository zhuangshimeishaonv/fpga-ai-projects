# Bare-metal Doom controls

## Return to the game console

The following gestures return from Doom to the resident game-console menu at
`0x06000000`:

- hold `Esc` for 1.2 seconds;
- hold all four DE1-SoC `KEY` buttons together for 1.2 seconds.

A short `Esc` press is deliberately left unchanged and opens or closes Doom's
own menu. Releasing an exit gesture before 1.2 seconds resets the hold timer.

The return check runs inside `DG_GetKey()`, which Doom calls from its permanent
game loop. It must not be placed after `doomgeneric_Create()`, because that
function initializes the engine and this port then requires the platform to
call `doomgeneric_Tick()` permanently.

The raw Doom image remains resident at `0x01000000`. Its initialized `.data`
state is snapshotted at `0x07000000` on first entry and restored before every
later entry. This is required because clearing `.bss` alone does not reset
newlib's heap cursor or Doom's initialized mutable globals.

## Regression gates

Host-side exit-policy test:

```bash
bash scripts/test_doom_exit_policy.sh
```

On-board menu-to-Doom test followed by Doom-to-menu return:

```powershell
& C:\FPGA\intelFPGA_lite\25.1\quartus\bin64\openocd.exe `
  -f C:\Users\viva\de1soc_gpu_gate\jtag_test_menu_key0.cfg
& C:\FPGA\intelFPGA_lite\25.1\quartus\bin64\openocd.exe `
  -f C:\Users\viva\de1soc_gpu_gate\jtag_test_doom_return.cfg
```

The second gate passes only when the mailbox changes back to `GCS1` and CPU0
executes in the resident game-console image.
