# Batched CORDIC and authoritative-model profiling checkpoint

Date: 2026-07-31

## Released programmable-logic image

- SOF SHA-256:
  `8C308856246BCE5F9AA6D0677A3624A5BBBB031CB590F213B8DC576F44E36488`
- Stage0 SHA-256:
  `701589FFE2A75AED88CAD1AFF1DC66015701EF8323489BE0F8760D9B99A48083`
- optimized profiled runtime SHA-256:
  `AA0161D88CD6DDA3B42654DADC24A954120D370BF3C17D4E8200D75ED68C2B57`

The standard release corner passed every setup and hold path group with zero
violating endpoints and zero unconstrained paths. Post-fit use is 16,405 ALMs,
31,708 registers, 241 RAM blocks and 64 DSP blocks.

## Physical batch-CORDIC gate

`scripts/jtag_audit_batch_cordic.cfg` cleared both queues, submitted four
phases without an intervening status round trip, then checked FIFO order and
count on every pop. The maximum error was five Q1.30 LSB and the test ended
with `BATCH_CORDIC_QUEUE_PASS`.

## H/D equivalence

The complete 41x80 model was generated on the board through the batch path.
Both output files are byte-identical to the accepted reverse-order dual-run
checkpoint:

- H SHA-256:
  `C04F0C33AFD0740936D256B2412A17C48A0CF0A678BC35BED9FCAE83319C0EAF`
- D SHA-256:
  `8A98E2114195FFB7608FF48769D9674FA961EF361562D00213C7DDA0C108F089`

## Measured bottleneck and optimization

The no-UART profiler uses HPS OSC1 timer0 at 25 MHz and records the original
Vitis `CHDBG` stage boundaries in DDR `0x03700000`. The unoptimized algorithm
took 112.610341 seconds. Its twelve `Exp_filter` calls consumed 102.207827
seconds (90.76%) because the original code recalculated an identical 9x9
`sqrt/exp` radial kernel for every output pixel.

Caching the 81 coefficients once per call, while retaining the original
window traversal, edge handling and accumulation order, reduced algorithm
time to 21.099241 seconds. The full JTAG command/dump wall time fell from
128.378 to 36.947 seconds. This is:

- 5.34x faster for the authoritative algorithm;
- 3.47x faster for the end-to-end JTAG validation transaction;
- byte-identical H and D.

After the optimized job, the bare-metal runtime remained live and returned
three of three ICMP replies from `192.168.10.2` in under 1 ms.

The next PL performance kernel is the 200x200 9x9 LSP filter. The profile
shows that a hardware implementation must target this stage before adding
more scalar transcendental units.

Evidence:

- `profile/model_profile.bin` and `profile/model_profile.txt`: baseline;
- `lut_optimized/model_profile.bin` and `lut_optimized/model_profile.txt`:
  equivalent weight-table implementation;
- both directories contain the corresponding JTAG log and dumped H/D.
