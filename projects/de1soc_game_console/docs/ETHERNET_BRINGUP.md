# Project-owned HPS Ethernet bring-up

The DE1-SoC KSZ9021 is now enabled by this project's own Platform Designer
system. No Linux image, old preloader, old handoff, or external FPGA workspace
is an input.

## Hardware contract

- HPS peripheral: EMAC1 in RGMII mode
- HPS pin set: `HPS I/O Set 0`
- EMAC1 PLL clock: 250 MHz
- PHY address: 1
- PHY ID: `0022:1611`
- MAC base: `0xFF702000`

The generated handoff must report `rgmii1 used=true`, `emac1_clk_hz=250000000`
and MIXED1IO0 through MIXED1IO13 assigned to EMAC1.

## Rebuild

Run from the project root:

```powershell
powershell -ExecutionPolicy Bypass -File scripts\regen_gpu_system.ps1
cd hardware\gpu_quartus
E:\intelFPGA_lite\25.1\quartus\bin64\quartus_sh.exe --flow compile gpu_bridge_gate -c gpu_bridge_gate
cd ..\..
powershell -ExecutionPolicy Bypass -File scripts\generate_emac1_handoff.ps1
wsl bash scripts/build_ddr_stage0.sh software/ddr_stage0/qts_800 `
  software/ddr_stage0/stage0_board_init.c `
  software/ddr_stage0/build_emac1_owned `
  official_sources/u-boot-socfpga-ACDS20.1STD.tar emac1-owned
```

## Verified artifacts

- SOF SHA-256:
  `39C863FF7E35CEEA6DAEC691F6735991A0592F7EBB472E37ADD4131051F4D4BD`
- Stage0 SHA-256:
  `03334114EE7C59B6BBAD506CB5162535FABA7B41C788A4E4994A351A77C65074`

Physical JTAG validation passed DDR, LWH2F, F2SDRAM, command ring, raster and
VGA scanout. A subsequent MDIO scan found the KSZ9021:

```text
EMAC1_PHY_FOUND address=1 id=0022:1611
EMAC1_PHY_SCAN_PASS
```

## Bare-metal packet loader

`software/net_loader` is a freestanding Cortex-A9 program linked at
`0x03000000`. It uses the HPS DesignWare GMAC directly; Linux, lwIP and a
bootloader network stack are not present.

The loader:

- programs the official DE1-SoC KSZ9021 RGMII skews from
  `socfpga_cyclone5_de1_soc.dts`;
- uses eight chained RX and TX descriptors in DDR;
- receives IPv4/UDP broadcast packets on `192.168.1.3:4510`;
- accepts only the explicit program, test and WAD DDR windows;
- validates every block and the complete file with CRC32;
- acknowledges the next committed offset so the sender can retry safely;
- optionally jumps to the received program after a validated FINISH packet.

Memory layout:

| Purpose | Address/range |
|---|---:|
| Doom/program destination | `0x01000000..0x01ffffff` |
| Network loader | `0x03000000` |
| Transfer test window | `0x08000000..0x080fffff` |
| RX descriptors | `0x0f000000` |
| TX descriptors | `0x0f001000` |
| RX buffers | `0x0f010000` |
| TX buffers | `0x0f020000` |
| WAD/assets | `0x10000000..0x13ffffff` |

Build:

```powershell
wsl bash -lc "cd /mnt/c/Users/minga/Desktop/vps/de1soc_baremetal_voxel_gpu && bash scripts/build_net_loader.sh"
```

Start the loader after the Stage0 gate:

```powershell
& 'C:\FPGA\intelFPGA_lite\25.1\quartus\bin64\openocd.exe' `
  -f 'C:\Users\viva\de1soc_gpu_gate\jtag_start_net_loader.cfg'
```

Send the WAD and then the executable from the remote Windows host:

```powershell
py -3 C:\Users\viva\de1soc_gpu_gate\udp_loader_send.py `
  C:\Users\viva\de1soc_gpu_gate\freedoom1.wad `
  --destination 0x10000000 --host 192.168.1.255 `
  --bind-ip 192.168.1.2 --chunk 1400

py -3 C:\Users\viva\de1soc_gpu_gate\udp_loader_send.py `
  C:\Users\viva\de1soc_gpu_gate\doom_baremetal.bin `
  --destination 0x01000000 --host 192.168.1.255 `
  --bind-ip 192.168.1.2 --chunk 1400 --execute
```

## Physical-board evidence

The packet layer and application launch passed on 2026-07-27:

- PHY status `0x034c`: 1000BASE-T, full duplex, link up;
- 3,238-byte test binary: sender CRC32 `0x85d1ecd4`;
- JTAG `verify_image` matched every received test byte at `0x08000000`;
- 28,795,076-byte WAD: CRC32 `0x5b55e156`, transfer complete;
- 474,844-byte Doom program: CRC32 `0xdf936217`, transfer complete;
- Doom mailbox advanced from frame 510 to 530 over a two-second run window;
- PL scanout advanced from frame 75,486 to 75,611;
- GPU and Doom fault words both remained zero;
- distributed JTAG samples across the network-loaded WAD all matched.

The observed stop-and-wait WAD rate was approximately 0.58 MiB/s. This is
already much faster than JTAG for the 28.8 MB asset and can be improved later
with a windowed ACK protocol without changing the FPGA bitstream.
