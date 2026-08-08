# Fresh HPS DDR stage0 status — passed on hardware

## Design boundary

- Device: DE1-SoC / Cyclone V `5CSEMA5F31C6`.
- Runtime: Cortex-A9 bare metal in HPS OCRAM; no Linux and no U-Boot boot flow.
- Hardware source: newly generated HPS Platform Designer system and handoff.
- Low-level implementation: clock manager, IOCSR, pinmux, SDRAM controller and
  PHY calibration code compiled from the official Intel/Altera ACDS 20.1 tag.
- TF card and nonvolatile flash are never accessed by this test.

## Built artifacts

| Artifact | SHA-256 |
|---|---|
| `hardware/quartus/output_files/hps_ddr_bringup.sof` | `07D7F70302B2484ADA03ADA5D48BBABCEBE6774DB3A215B38BB57089E9305B39` |
| `software/ddr_stage0/build_v3/ddr_stage0.elf` | `3533635CBA0B6003E4C34B9AACAB5D46CCF47C97D30CFA3883B359DD47163833` |
| `software/ddr_stage0/build_v3/ddr_stage0.bin` | `FBB91DBCE2D902983EE76E8AFAEB447424F3AAEB2A8F1E25863AEC536BA50362` |

The stage0 load image occupies 48,919 bytes of the 64 KiB HPS OCRAM and starts
at `0xFFFF0000`.

## JTAG diagnostics

The stage0 publishes progress without requiring a UART:

| Address | Meaning |
|---|---|
| `0xFFD08094` | magic, must be `0x44524454` |
| `0xFFD08098` | status; final pass is `0x600D600D` |
| `0xFFD0809C` | stage detail or failure address |
| `0x00101000` | 64-byte DDR test report after calibration |

The test checks all 32 data bits, power-of-two address aliases over the 1 GiB
address span, one word per MiB across memory, and 64 KiB windows near the
beginning and end of DDR.

## Remote deployment

All required files are already present at:

`C:\Users\viva\de1soc_ddr_stage0`

When `jtagconfig` again lists both `4BA00477` and `02D120DD`, execute:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass `
  -File C:\Users\viva\de1soc_ddr_stage0\remote_run_ddr_stage0.ps1 `
  -ExpectedSofSha256 07D7F70302B2484ADA03ADA5D48BBABCEBE6774DB3A215B38BB57089E9305B39 `
  -ExpectedBinSha256 FBB91DBCE2D902983EE76E8AFAEB447424F3AAEB2A8F1E25863AEC536BA50362
```

Expected terminal marker:

`DDR_STAGE0_1G_ADDRESS_SPAN_SELFTEST_PASS`

## Hardware result

Passed on the physical DE1-SoC through USB-Blaster on 2026-07-26.  Quartus
detected HPS `4BA00477` and FPGA `02D120DD`, configured the fresh SOF, verified
the OCRAM image, and ran the stage0 to completion.

```text
DDR_STAGE0_MAILBOX magic=0x44524454 status=0x600D600D detail=0x000086F7
DDR_STAGE0_REPORT magic=0x44525054 version=1 status=0x600D600D
DDR_STAGE0_REPORT fail_addr=0x00000000 expected=0x00000000 actual=0x00000000
DDR_STAGE0_REPORT checks=34551 ddr_bytes=0x40000000
DDR_STAGE0_1G_ADDRESS_SPAN_SELFTEST_PASS
```

CPU0 was left halted in OCRAM at `PC=0xFFFF0D9C`; MMU and data cache were
disabled.  No TF-card or nonvolatile flash access occurred.

## GPU bridge gate result

The fresh GPU bridge project also passed on the physical board. Its SOF
SHA-256 is `B957AD1AB37A660F4CDF612625539156BA7E608B0B6A6609D0E175B8729A2A33`;
the bridge-aware OCRAM image SHA-256 is
`90664A0FBD57EA6F17086554D7450B89DD9EAAD20D9E3E5DEA209A6409FF109E`.

Stage0 released the bridges only after DDR calibration, read hardware ID
`0x56475831` and ABI `0x00010000` through LWH2F, then commanded the FPGA to
write four 128-bit words to HPS DDR through F2SDRAM. CPU validation and an
independent JTAG readback both passed:

```text
GPU_GATE_CSR hw_id=0x56475831 abi=0x00010000 caps=0x00000001 status=0x00000001
GPU_GATE_DMA completed=4 fault=0x00000000 fault_addr=0x00000000
GPU_GATE_DDR beat0=C001D00D_55AA33CC_89ABCDEF_01234567
GPU_GATE_DDR beat3=C001D00D_55AA33CC_89ABCDEF_01234567
GPU_GATE_FULL_HARDWARE_PASS
```

The first post-power-cycle attempt entered the Abort vector because CPU0 was
already in BootROM Abort mode and therefore had an unusable banked stack. The
JTAG loader now explicitly selects Supervisor mode and initializes SP, LR and
PC before entering the OCRAM image.

## Raster, VGA and command-scene gate

The VGA-enabled production artifact is
`hardware/gpu_quartus/output_files/gpu_bridge_gate.sof`, SHA-256
`BAE86BDD25C6844A069AF0EBD1F76DAB5E2E4BDA0EDCD1A742B8945D8061D0DA`.
Its final slow-85 C timing margins are +0.394 ns for the 100 MHz GPU domain
and +33.787/+6.045 ns setup/hold for the registered VGA interface. TimeQuest
reports zero unconstrained clocks, ports and paths.

The voxel-scene OCRAM image is
`software/ddr_stage0/build_voxel_scene/ddr_stage0.bin`, SHA-256
`5AE345EE5D72E8AEC95E6156C4CD1D15DE1D0D7D8E93CBF763437457D2EF6E3F`.
It occupies 51,087 bytes of the 64 KiB OCRAM aperture. Physical JTAG proof:

```text
VOXEL_SCENE_RING head=1824 tail=1824 fault=0x00000000
VOXEL_SCENE_PIXEL sky   color=5D9F depth=FFFF
VOXEL_SCENE_PIXEL grass color=4D45 depth=5000
VOXEL_SCENE_PIXEL path  color=D5AD depth=3700
VOXEL_SCENE_PIXEL tree  color=2445 depth=2100
VOXEL_SCENE_PIXEL house color=A406 depth=2400
VOXEL_SCENE_JTAG_READBACK_PASS
```
