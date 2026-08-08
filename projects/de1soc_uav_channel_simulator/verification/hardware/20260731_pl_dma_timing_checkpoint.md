# PL acceleration, DMA and timing checkpoint

Date: 2026-07-31

This checkpoint intentionally stops before changing the PC comparison logic.
It captures the final compiled FPGA image, the matching Stage0/runtime images,
the complete release-corner timing evidence, the DMA fix and the current
end-to-end numerical-comparison failure for continuation on the next work day.

## Artifact identity

- SOF: `channel_simulator.sof`
  - size: 7,370,212 bytes
  - SHA-256: `CBA8F203D9153DC2FC61CD211410614CAC847698C48377D07AD534CC298E3537`
- runtime: `channel_runtime.bin`
  - SHA-256: `BD3CBFDA4C41C94CA9BB054243C16E436A13AEB67B4E6795E40E747FAF223880`
- Stage0: `ddr_stage0.bin`
  - SHA-256: `701589FFE2A75AED88CAD1AFF1DC66015701EF8323489BE0F8760D9B99A48083`
- Quartus Fitter seed: 2

The curated checkpoint copy is stored at:

`E:\FPGA_Projects\de1soc_uav_channel_simulator\release\de1soc_uav_channel_20260731_pl_dma_timing_checkpoint`

## Timing gate

Only the designated current release corner was used as the gate:

`Slow 1100mV 85C Model`

The dedicated exhaustive script used an endpoint limit of 1,000,000 and
exported every negative-slack setup and hold endpoint in this corner. It did
not inspect or gate on every process corner.

- all setup violations: 0
- all hold violations: 0
- structural violation groups: 0
- design fully constrained for setup and hold

Evidence is in `verification/timing/standard_corner_all_*` and
`logs/all_standard_corner_export_final.log`.

## Final fitted resources

- ALMs: 17,356 / 32,070 (54%)
- registers: 32,465
- block memory: 1,524,320 / 4,065,280 bits (37%)
- M10K: 273 / 397 (69%)
- DSP: 69 / 87 (79%)

The 64-entry by 144-bit convolution-output FIFO is inferred as four M10K
blocks. It is no longer implemented as a large ALM array.

## Verified changes

1. The convolution-output FIFO was expanded to 64 entries and receives
   high-water backpressure at 48 entries.
2. FIFO reads and the DDR write payload/address are registered.
3. A severe DDR waitrequest test opens the bus for only 16 of every 96 cycles.
   The 512-sample test completes 64 input reads, 128 output writes and 512
   outputs without overflow.
4. Local reset synchronizers were added to the convolver/model-engine paths.
5. AD7928 `adc_din` is driven through a dedicated registered IO stage.
6. All RTL regression tests passed after these changes.

## Physical-board evidence

The new SOF was programmed through JTAG and the matching Stage0/runtime images
were loaded successfully. Runtime heartbeat, ADC count and frame count all
advanced.

The integrated model job completed with:

```text
MODEL_PIPELINE id=4D504C32 version=00020001 status=00000005 opcode=2
cycles=12070835 outputs=800000 coeff_addr=6560 altitude_addr=19
MODEL_PIPELINE_AUDIT_PASS
```

The formerly failing DDR convolution DMA now passes on hardware:

```text
CONVOLVER runtime_flags=00000000 csr_status=0000050C
dma_status=00000002 dma_outputs=512 read_beats=64 write_beats=128
```

This proves that the output-FIFO overflow/deadlock is fixed in the physical
F2SDRAM path.

## Deliberately unresolved numerical gate

The first PC comparison reported:

```text
h_nmse_db=-9.615371
convolution_nmse_db=-10.953903
maximum_delay_error_samples=221.034269998
path_mask_equal=false
PC_BOARD_VGA_COMPARISON_FAIL
```

Do not lower the acceptance thresholds. Investigation found a concrete format
mismatch to address first: `native_model_check.c` writes the raw 41x80 H/D
rows, while `commit_arm_model_output()` validates and pair-compacts every row,
removing invalid paths and shifting later valid H/D pairs forward. The PC
comparator currently compares the raw reference directly against the compacted
board representation. That explains the unequal path mask and large apparent
delay error, but the comparator has intentionally not been changed in this
checkpoint.

## Continuation order

1. Add the exact `valid_model_path()` and pair-compaction operation to the PC
   reference side before calculating CRC, H NMSE, delay error or convolution.
2. Re-run the comparison without changing the numerical thresholds:
   H NMSE <= -50 dB, convolution NMSE <= -50 dB, delay error <= 0.5 sample and
   equal compacted path masks.
3. If it still fails, compare the PL filter and altitude-interpolation outputs
   stage by stage against the CPU floating-point loop; do not infer the cause
   from final H/D alone.
4. On PASS, confirm the metrics are visible on VGA page 8 and archive the
   final board/PC CRC values.

