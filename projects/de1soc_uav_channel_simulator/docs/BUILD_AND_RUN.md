# Build and run

## Required tools

- Quartus Prime Lite 25.1 at `E:\intelFPGA_lite\25.1\quartus`
- Intel SoC EDS 20.1 embedded tools for the proven Cyclone V handoff flow
- WSL with `arm-none-eabi-gcc` and Icarus Verilog
- MATLAB for golden-vector generation, tests and the host UI
- USB-Blaster connected to the DE1-SoC

The target is fixed to `5CSEMA5F31C6`.

## Rebuild

From PowerShell:

```powershell
& E:\FPGA_Projects\de1soc_uav_channel_simulator\scripts\regen_channel_system.ps1
& E:\FPGA_Projects\de1soc_uav_channel_simulator\scripts\compile_channel_simulator.ps1
& E:\FPGA_Projects\de1soc_uav_channel_simulator\scripts\run_rtl_tests.ps1
wsl.exe bash -lc "cd /mnt/e/FPGA_Projects/de1soc_uav_channel_simulator && ./scripts/build_channel_runtime.sh"
```

Generate a fresh HPS handoff and Stage0 after changing HPS parameters:

```powershell
& E:\FPGA_Projects\de1soc_uav_channel_simulator\scripts\generate_channel_handoff.ps1
```

The handoff script deliberately selects `channel_system_hps` and validates
the EMAC pin-mux output. Do not reuse handoff files from the earlier game/GPU
projects.

Generate deterministic data from the read-only original project:

```matlab
prepare_golden_vectors
generate_cluster_scene_header
```

## JTAG boot

Power on the board with USB-Blaster, VGA, Ethernet and DDR available. No TF
card or Linux image is used.

Run `scripts\package_release.ps1`, then copy its flat `deploy` directory to
`C:\Users\viva\de1soc_uav_channel` on the Windows host attached to USB-Blaster.

```powershell
$deploy = 'C:\Users\viva\de1soc_uav_channel'
$sofHash = (Get-FileHash "$deploy\channel_simulator.sof").Hash
$stage0Hash = (Get-FileHash "$deploy\ddr_stage0.bin").Hash
$runtimeHash = (Get-FileHash "$deploy\channel_runtime.bin").Hash
& "$deploy\halt_and_verify_hps.ps1" -DeployDir $deploy
& "$deploy\program_channel_sof_and_stage0.ps1" -DeployDir $deploy `
  -ExpectedSofSha256 $sofHash -ExpectedStage0Sha256 $stage0Hash
& "$deploy\load_channel_runtime.ps1" -DeployDir $deploy `
  -ExpectedBinSha256 $runtimeHash
```

The first command:

- verifies the expected HPS/FPGA TAP IDs;
- programs the SOF;
- performs two-phase HPS halt verification;
- loads Stage0 at OCRAM `0xffff0000`;
- checks DDR, bridges and the four PL core IDs.

The second command loads `channel_runtime.bin` to DDR `0x06800000`, starts it,
then checks the runtime mailbox, framebuffer counter, ADC, accelerator and
model IDs.

## Network

Configure the host adapter:

```powershell
New-NetIPAddress -InterfaceAlias "Ethernet" -IPAddress 192.168.10.1 `
  -PrefixLength 24
```

The board is `192.168.10.2`, UDP port 5005. It is a small bare-metal UDP/ARP
endpoint, not an SSH or ICMP Linux host; use the MATLAB client `ping` method
or a UDP request rather than treating ICMP ping as the primary health check.

MATLAB:

```matlab
addpath("E:\FPGA_Projects\de1soc_uav_channel_simulator\host\matlab");
c = De1SocChannelClient;
c.connect;
c.ping;
c.getStatus;
c.uploadBuiltIn("prbs", 41 * 512);
c.start("digital", 512);
```

Open `ChannelConvolutionEthApp` for the original analysis UI plus digital and
closed-loop controls. `uploadBuiltIn` accepts `"sine"`, `"2ask"` and
`"prbs"`; `uploadWaveform` accepts arbitrary MATLAB vectors.

For a short continuous experiment, run:

```matlab
RealtimeChannelDashboardApp
```

Choose a duration and 1.0, 0.5 or 0.25 s interval. MATLAB sends one model
configuration, while the board itself advances the generated H/D frames and
redraws VGA pages 0--4 at that interval. The MATLAB plots are an optional
mirror/analysis view; they are not the source of the VGA image. The board can
be checked without MATLAB by running `scripts\verify_realtime_vga.py` from
the host on `192.168.10.1`.

## Analog wiring

Before enabling closed loop:

1. connect external LTC2607 channel A to DE1-SoC AD7928 ADC0;
2. connect external LTC2607 channel B to AD7928 ADC1;
3. join analog grounds;
4. confirm voltage ranges and offsets are safe for both ADC inputs;
5. run DAC/ADC offset and gain calibration from MATLAB.

Do not connect an unknown bipolar or over-range source directly to AD7928.
