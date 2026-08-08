# DE1-SoC -100 dB hardware acceptance (Q1.20 pending)

Date: 2026-08-01

## Superseded Q1.15 checkpoint identity

- SOF: `hardware/quartus/output_files/channel_simulator.sof`
- SOF SHA-256:
  `D468C012EDB89A7B3E720EFFC5F144E055CC4E4FBD4C9D3A22D91C2827289D47`
- Runtime SHA-256:
  `3812A2F2A869CC3F7780D771059F7D153447462266285004B70242506DA6E4C8`
- Stage0 SHA-256:
  `701589FFE2A75AED88CAD1AFF1DC66015701EF8323489BE0F8760D9B99A48083`

## Functional correction

Every digital DMA start now performs a synchronous clean restart of the
convolver history pointers, valid-history count, sample counters, and all
pipeline-valid stages. Coefficient RAM and the active coefficient bank are
preserved. The clear signal is distributed through eight preserved local
registers so the 200 MHz pipeline does not receive a single 10k+ fanout net.

The RTL regression first runs a nonzero convolution, issues `soft_clear`, and
then proves that the first delayed-path output of the next job is exactly zero.

## Timing gate

- Formal release corner: `Slow 1100mV 85C Model`
- Query: all negative-slack endpoints, `npaths=1000000`
- Setup violations: `0`
- Hold violations: `0`
- Evidence:
  `verification/timing/standard_corner_all_setup_violations.rpt`,
  `verification/timing/standard_corner_all_hold_violations.rpt`, and
  `verification/timing/standard_corner_all_violation_counts.txt`

## Historical Q1.15 implementation-consistency result

The board generated the ARM-reference and PL H/D records from the same frozen
random inputs. The PC tool then forced a fresh 512-sample DMA convolution; it
did not reuse an earlier completed output buffer.

- H implementation NMSE: `-inf dB` (bit-for-bit identical to the Q1.15 model)
- Convolution implementation NMSE: `-inf dB` (bit-for-bit identical to the Q1.15 model)
- Maximum delay error: `0.000000000` samples
- Path mask: exact match
- PC CRC32: `81F00F7C`
- Board CRC32: `81F00F7C`
- Result: `PC_BOARD_VGA_COMPARISON_PASS`

This result does **not** satisfy the revised release definition by itself. The
same checkpoint measured only about `-82.664 dB` for H and `-79.480 dB` for
convolution against the floating-point MATLAB reference. It proves transport
and RTL/software consistency, not `-100 dB` numerical accuracy.

The replacement Q1.20 build must populate a new release identity and board
result here only after it passes all of the following on physical hardware:

- floating-point-reference H NMSE <= `-100 dB`;
- floating-point-reference convolution NMSE <= `-100 dB`;
- exact-fixed-model-to-PL implementation NMSE <= `-140 dB`;
- maximum D error <= `0.5` sample and exact valid-path mask;
- all setup and hold violation counts are zero at `Slow 1100mV 85C Model`.
