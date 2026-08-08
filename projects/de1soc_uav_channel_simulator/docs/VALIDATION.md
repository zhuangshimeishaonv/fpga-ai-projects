# Validation and release gates

## Automated tests

Run:

```powershell
& E:\FPGA_Projects\de1soc_uav_channel_simulator\scripts\run_rtl_tests.ps1
```

The Icarus suite covers:

- 40-lane/80-path delayed convolution, rounding and bank commit;
- AD7928 alternating ADC0/ADC1 command sequencing, tags and FIFO;
- microcode, deterministic RNG, Gaussian, square root, CORDIC and SIMD dot;
- F2SDRAM-style 128-bit DMA feed and drain.

The one-million-sample cycle-accurate throughput test uses the installed
compiled ModelSim engine:

```powershell
& E:\FPGA_Projects\de1soc_uav_channel_simulator\scripts\run_modelsim_throughput.ps1
```

It passes 1,000,000 accepted and produced samples with exactly one accepted
sample per two 200-MHz cycles and zero source stalls. The saved transcript is
`verification/simulation/modelsim_throughput.log`. The slower Icarus variant
remains available behind `run_rtl_tests.ps1 -LongThroughput`.

MATLAB:

```matlab
runtests("E:\FPGA_Projects\de1soc_uav_channel_simulator\host\matlab\test_numerical_contracts.m")
```

Current deterministic numeric results are stored in
`verification/golden/numerical_contracts.json`. Acceptance thresholds are:

- H coefficient NMSE no worse than -100 dB;
- end-to-end complex convolution NMSE no worse than -100 dB;
- D quantization error no more than 0.5 sample;
- RMS delay-spread distribution and temporal ACF relative errors no more
  than 1%.

## Timing

Only `Slow 1100mV 85C Model` is the formal release corner. This matches the
requested single standard analysis corner; other process/temperature corners
remain informational.

Run:

```powershell
& E:\FPGA_Projects\de1soc_uav_channel_simulator\scripts\analyze_standard_corner.ps1
```

The gate rejects a report unless:

- the 200 MHz `channel_pll` generated clock is present;
- every final setup and hold summary clock/path group has non-negative slack
  and TNS;
- all unconstrained clock/input/output classes are zero;
- every detailed timing panel is captured in the JSON evidence.

It does not approve a build by reading only one worst path.

The all-endpoint violation audit is a separate mandatory release gate:

```powershell
& E:\intelFPGA_lite\25.1\quartus\bin64\quartus_sta.exe `
    -t E:\FPGA_Projects\de1soc_uav_channel_simulator\scripts\report_all_standard_corner_violations.tcl
& E:\FPGA_Projects\de1soc_uav_channel_simulator\scripts\analyze_all_standard_corner_violations.ps1
```

It requests `less_than_slack 0`, `npaths 0`, and `nworst 1`, so every
negative-slack endpoint in the standard corner is enumerated rather than a
top-N sample. Both setup and hold counts must be zero.

## Current automated release evidence

- standard-corner result: PASS;
- 200 MHz accelerator setup slack: 0.031 ns, TNS 0 ns;
- setup violating endpoints: 0;
- hold violating endpoints: 0;
- unconstrained paths: 0;
- one-million-sample ModelSim throughput: PASS at one sample per two
  200 MHz cycles;
- H coefficient NMSE: -82.664 dB;
- worst-snapshot convolution NMSE: -79.480 dB;
- maximum D error: 0.499868 sample;
- RMS delay-spread CDF relative error: 0.6438%;
- temporal ACF relative error: 0.0006%.

Post-fit resource usage is 14,995/32,070 ALMs (47%), 30,556 registers,
64/87 DSP blocks (74%), 222/397 RAM blocks (56%), and
1,136,448/4,065,280 block-memory bits (28%).

## Hardware bring-up completed on 2026-07-30

After a full board and remote-host restart, the released SOF and Stage0 were
loaded again from a clean volatile state. The following physical gates passed:

- JTAG chain IDs `4BA00477` (HPS) and `02D120DD` (FPGA);
- Stage0 DDR test with 34,551 checks, bridge release and FPGA-ready mode 4;
- display, ADC, accelerator and model LWH2F IDs;
- runtime remained in ARM Supervisor mode with PC inside the runtime image;
- over a five-second audit interval, heartbeat advanced 1314 to 2107, ADC
  samples advanced 63,547 to 104,965, and VGA frames advanced 473 to 782;
- after real network traffic, heartbeat/ADC/frame counters reached
  49,104/2,390,373/17,788 without entering Abort mode;
- ICMP returned three of three packets in under 1 ms;
- UDP `PING` echoed correctly and `GET_META` returned 138 bytes.

The exact transcript is saved in
`verification/hardware/20260730_reboot_bringup.txt`.

## Model responsiveness and repeatability audit on 2026-07-31

- accepted runtime SHA-256:
  `DCDF5EA33914709E2ED25B4A9F61A1C93BA13DDBF5778EEA8B41353566A7BD0F`;
- runtime size: 315904 bytes;
- all four native scenario hashes passed unchanged;
- all five short RTL regressions passed (convolver, ADC, model engine, DMA,
  and display/buttons);
- physical baseline result hash: `8EB9AB22` on two consecutive runs;
- consecutive physical 48-stage model profiles: 22.193280 and 22.191124
  seconds;
- while RUNNING, VGA advanced 123 frames in two seconds and the operation-page
  activity strip changed two sampled words;
- after DONE, heartbeat, ADC capture and VGA frame counters all resumed and
  the CPU remained in Supervisor mode.

The exact accepted profiles are
`verification/hardware/model_profile_accepted_final.bin` and
`verification/hardware/model_profile_accepted_repeat.bin`.

## Physical acceptance still required

These gates cannot be proven by RTL simulation:

1. calibrate both LTC2607 channels and both AD7928 channels;
2. run digital mode for at least 1,000,000 samples without DMA FIFO error;
3. run closed loop for ten minutes without ADC overflow or I2C error;
4. require calibrated ADC1 versus expected `Re{y}` correlation >= 0.98 and
   normalized full-scale RMSE <= 3%;
5. inspect all four VGA pages and button actions;
6. run a long constant-temperature 100 MS/s stress test.

Until those board tests are recorded, the release is an engineering candidate,
not a physically accepted instrument.
